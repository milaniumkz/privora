import express, { Router } from 'express';
import { createHmac, randomBytes, timingSafeEqual } from 'node:crypto';
import { execFile } from 'node:child_process';
import { mkdtemp, writeFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { promisify } from 'node:util';
import { auth, identifier } from './auth.js';
import { db, transaction } from './db.js';
import { integer, one, requireThat, text } from './http.js';
import { audit } from './management.js';
import { brandAccess, brandBranch, isoDate, publishedPost } from './brand-access.js';

export const brands = Router();
const editor = auth('owner','cashier','admin');
const client = auth('client');
const admin = auth('admin');
const runProbe = promisify(execFile);
const localPreviewKey = randomBytes(32);
const mediaHmac = (id,until) => createHmac('sha256',process.env.MCLUB_QR_KEY ?? localPreviewKey)
  .update(`brand-media:${id}:${until}`).digest('hex');
export function previewMedia(media) {
  const until = Math.floor(Date.now()/1000)+300;
  return media.map(row=>({...row,preview:`${until}.${mediaHmac(row.id,until)}`}));
}
function permitsPreview(id,token) {
  const match = typeof token==='string' && /^(\d{10,12})\.([a-f0-9]{64})$/.exec(token);
  if (!match || Number(match[1])<=Date.now()/1000) return false;
  return timingSafeEqual(Buffer.from(mediaHmac(id,match[1])),Buffer.from(match[2]));
}

const postFields = `p.id,p.organization_id AS "brandId",p.branch_id AS "branchId",o.name AS brand,
  p.body,p.state,p.pinned,p.publish_at AS "publishAt",o.avatar_id AS "avatarId",
  (SELECT coalesce(json_agg(json_build_object('id',m.id,'type',m.content_type) ORDER BY x.ord),'[]')
    FROM unnest(p.media) WITH ORDINALITY x(id,ord) JOIN brand_media m ON m.id=x.id) AS media,
  (SELECT count(*)::int FROM post_actions WHERE post_id=p.id AND action='like') AS likes,
  (SELECT count(*)::int FROM post_comments WHERE post_id=p.id) AS comments`;
export const postProjection = postFields;

export async function mediaIds(c,brand,values,max = 8,photosOnly = false) {
  requireThat(Array.isArray(values) && values.length<=max && new Set(values).size===values.length &&
    values.every(value=>typeof value==='string'),400,'invalid_media');
  const {rows} = await c.query(`SELECT id FROM brand_media WHERE organization_id=$1 AND id::text=ANY($2::text[])
    AND (NOT $3 OR content_type LIKE 'image/%')`,[brand,values,photosOnly]);
  requireThat(rows.length===values.length,400,'invalid_media');
  return values;
}

brands.patch('/admin/brands/:id/verification',admin,async (req,res) => {
  requireThat(typeof req.body?.verified==='boolean',400,'invalid_status');
  await transaction(async c => {
    const brand = await one(c,'UPDATE organizations SET verified=$2 WHERE id=$1 RETURNING id',
      [req.params.id,req.body.verified]);
    requireThat(brand,404,'brand_not_found');
    await audit(c,req.user,'brand.verification_changed',brand.id,text(req.body?.reason,300));
  });
  res.sendStatus(204);
});
brands.get('/brands',async (req,res) => {
  const q = typeof req.query.q==='string' ? req.query.q.trim().slice(0,120) : '';
  const city = typeof req.query.city==='string' ? req.query.city : null;
  res.json((await db.query(`SELECT o.id,o.name,o.description,o.avatar_id AS "avatarId" FROM organizations o
    WHERE o.active AND o.verified AND ($1='' OR strpos(lower(o.name||' '||o.description),lower($1))>0
      OR EXISTS (SELECT 1 FROM branches b WHERE b.organization_id=o.id AND b.active
        AND strpos(lower(b.name||' '||b.address),lower($1))>0))
    AND ($2::text IS NULL OR EXISTS (SELECT 1 FROM branches b WHERE b.organization_id=o.id AND b.active AND city_id=$2))
    ORDER BY o.name LIMIT 60`,[q,city])).rows);
});

brands.get('/brands/:id',async (req,res) => {
  const row = await one(db,`SELECT id,name,description,club_terms AS "clubTerms",avatar_id AS "avatarId",
    cover_id AS "coverId",(SELECT count(*)::int FROM brand_follows WHERE organization_id=o.id) AS followers
    FROM organizations o WHERE id=$1 AND active AND verified`,[req.params.id]);
  requireThat(row,404,'brand_not_found');
  const {rows} = await db.query(`SELECT b.id,b.name,b.address,b.hours,b.phone,b.city_id AS "cityId",b.district,dp.base_percent AS "basePercent",
    CASE WHEN b.club_discount_override THEN b.club_discount_percent ELSE
      (SELECT v.percent FROM offers o JOIN offer_versions v ON v.offer_id=o.id WHERE o.branch_id=b.id
      AND v.status='published' AND v.schedule_span @> now() ORDER BY o.id LIMIT 1) END AS "clubPercent",
    (SELECT coalesce(json_agg(json_build_object('id',i.id,'title',i.title,'price',i.price,'kind',i.kind,
      'description',i.description,'bookingMinutes',i.booking_minutes) ORDER BY i.created_at DESC),'[]')
      FROM (SELECT * FROM shop_items WHERE branch_id=b.id AND active ORDER BY created_at DESC LIMIT 100) i) AS items,
    (SELECT id FROM offers o WHERE o.branch_id=b.id ORDER BY id LIMIT 1) AS "offerId"
    FROM branches b CROSS JOIN discount_policy dp WHERE organization_id=$1 AND active ORDER BY name`,[row.id]);
  res.json({...row,branches:rows});
});

brands.get('/brands/:id/posts',async (req,res) => {
  res.json((await db.query(`SELECT ${postFields} FROM brand_posts p JOIN organizations o ON o.id=p.organization_id
    WHERE o.id=$1 AND ${publishedPost} ORDER BY p.pinned DESC,p.publish_at DESC LIMIT 100`,[req.params.id])).rows);
});

brands.get('/me/brands/:id/follow',client,async (req,res) => {
  res.json({following:Boolean(await one(db,'SELECT 1 FROM brand_follows WHERE organization_id=$1 AND account_id=$2',
    [req.params.id,req.user.id]))});
});
brands.put('/me/brands/:id/follow',client,async (req,res) => {
  requireThat(typeof req.body?.following==='boolean',400,'invalid_input');
  if (req.body.following) {
    await db.query(`INSERT INTO brand_follows SELECT id,$2 FROM organizations WHERE id=$1 AND active AND verified
      ON CONFLICT DO NOTHING`,[req.params.id,req.user.id]);
  } else {
    await db.query('DELETE FROM brand_follows WHERE organization_id=$1 AND account_id=$2',[req.params.id,req.user.id]);
  }
  res.sendStatus(204);
});

brands.get('/partner/brands',editor,async (req,res) => {
  res.json((await db.query(`SELECT o.id,o.name,o.description,o.club_terms AS "clubTerms",
    o.avatar_id AS "avatarId",o.cover_id AS "coverId",
    ($1='admin' OR ($1='owner' AND access.member)) AS owner,
    ($1='admin' OR ($1='owner' AND access.member) OR coalesce(d.editorial,false)) AS editorial,
    ($1='admin' OR ($1='owner' AND access.member) OR coalesce(d.advertising,false)) AS advertising
    FROM organizations o LEFT JOIN brand_staff d ON d.organization_id=o.id AND d.account_id=$2
    CROSS JOIN LATERAL (SELECT EXISTS (SELECT 1 FROM memberships m JOIN branches b ON b.id=m.branch_id
      WHERE m.account_id=$2 AND b.organization_id=o.id) AS member) access
    WHERE $1='admin' OR access.member OR d.editorial OR d.advertising ORDER BY o.name`,[req.user.role,req.user.id])).rows);
});

brands.put('/partner/brands/:id/profile',editor,async (req,res) => {
  const b = req.body ?? {};
  const brandId = req.params.id;
  await transaction(async c => {
    await brandAccess(c,req.user,brandId,'editorial');
    await mediaIds(c,brandId,[...new Set([b.avatarId,b.coverId].filter(Boolean))],2,true);
    await c.query('UPDATE organizations SET description=$2,club_terms=$3,avatar_id=$4,cover_id=$5 WHERE id=$1',
      [brandId,b.description===''?'':text(b.description,2000),b.clubTerms===''?'':text(b.clubTerms,2000),
        b.avatarId ?? null,b.coverId ?? null]);
    await audit(c,req.user,'brand.profile_saved',brandId);
  });
  res.sendStatus(204);
});

brands.put('/partner/brands/:id/staff/:account',editor,async (req,res) => {
  const {editorial,advertising} = req.body ?? {};
  requireThat(typeof editorial==='boolean' && typeof advertising==='boolean',400,'invalid_input');
  await transaction(async c => {
    const brand = await brandAccess(c,req.user,req.params.id,'owner');
    const subject = await one(c,`SELECT a.id FROM accounts a JOIN memberships m ON m.account_id=a.id
      JOIN branches b ON b.id=m.branch_id WHERE a.id::text=$1 AND b.organization_id=$2
      AND a.active AND a.role IN ('owner','cashier') LIMIT 1`,[req.params.account,brand.id]);
    requireThat(subject,404,'staff_not_found');
    await c.query(`INSERT INTO brand_staff VALUES ($1,$2,$3,$4) ON CONFLICT (organization_id,account_id) DO UPDATE
      SET editorial=EXCLUDED.editorial,advertising=EXCLUDED.advertising`,[brand.id,subject.id,editorial,advertising]);
    await audit(c,req.user,'brand.staff_permissions',subject.id,brand.id);
  });
  res.sendStatus(204);
});

const mediaTypes = ['image/png','image/jpeg','image/webp','video/mp4'];
async function validateMedia(type,bytes) {
  if (!Buffer.isBuffer(bytes) || bytes.length<12) return false;
  if (type==='image/png') return bytes.length<=2*1024*1024 && bytes.subarray(0,8).toString('hex')==='89504e470d0a1a0a';
  if (type==='image/jpeg') return bytes.length<=2*1024*1024 && bytes.subarray(0,3).toString('hex')==='ffd8ff';
  if (type==='image/webp') return bytes.length<=2*1024*1024 && bytes.toString('ascii',0,4)==='RIFF' && bytes.toString('ascii',8,12)==='WEBP';
  if (type!=='video/mp4' || bytes.toString('ascii',4,8)!=='ftyp') return false;
  const folder = await mkdtemp(join(tmpdir(),'mclub-post-'));
  try {
    const path = join(folder,'upload.mp4');
    await writeFile(path,bytes);
    const result = await runProbe('ffprobe',['-v','error','-protocol_whitelist','file','-show_format',
      '-show_streams','-of','json',path],{timeout:4000,maxBuffer:128*1024});
    const data = JSON.parse(result.stdout);
    const video = data.streams?.find(stream=>stream.codec_type==='video');
    const duration = Number(data.format?.duration);
    return video?.codec_name==='h264' && video.width<=1920 && video.height<=1920 && duration>0 && duration<=30;
  } catch {
    return false;
  } finally {
    await rm(folder,{recursive:true,force:true});
  }
}

brands.post('/partner/brands/:id/media',editor,async (req,res,next) => {
  const brand = req.params.id;
  const purpose = req.query.purpose==='advertising' ? 'advertising' : 'editorial';
  await brandAccess(db,req.user,brand,purpose);
  next();
},express.raw({type:mediaTypes,limit:'12mb'}),async (req,res) => {
  const type = req.get('Content-Type');
  requireThat(await validateMedia(type,req.body),400,'invalid_brand_media');
  const id = identifier();
  await db.query('INSERT INTO brand_media (id,organization_id,content_type,bytes) VALUES ($1,$2,$3,$4)',
    [id,req.params.id,type,req.body]);
  res.status(201).json(previewMedia([{id,type}])[0]);
});

brands.get('/brand-media/:id',async (req,res) => {
  const row = await one(db,`SELECT m.bytes,m.content_type FROM brand_media m JOIN organizations o ON o.id=m.organization_id
    WHERE m.id::text=$1 AND ($2 OR (o.active AND o.verified AND (m.id IN (o.avatar_id,o.cover_id)
      OR EXISTS (SELECT 1 FROM brand_posts p WHERE p.organization_id=o.id AND m.id=ANY(p.media) AND ${publishedPost})
      OR EXISTS (SELECT 1 FROM feed_promotions f WHERE f.organization_id=o.id
        AND m.id=ANY(f.media) AND f.state='active' AND now()>=f.starts_at AND now()<f.ends_at)
      OR EXISTS (SELECT 1 FROM ad_creatives ac WHERE ac.organization_id=o.id AND ac.active AND m.id=ANY(ac.media)))))`,[req.params.id,permitsPreview(req.params.id,req.query.preview)]);
  requireThat(row,404,'media_not_found');
  const length = row.bytes.length;
  res.type(row.content_type).set('Accept-Ranges','bytes');
  if (req.headers.range) {
    const ranges = req.range(length);
    if (ranges===-1 || ranges===-2 || ranges.length!==1) {
      return res.status(416).set('Content-Range',`bytes */${length}`).end();
    }
    const {start,end} = ranges[0];
    return res.status(206).set('Content-Range',`bytes ${start}-${end}/${length}`).send(row.bytes.subarray(start,end+1));
  }
  res.send(row.bytes);
});

brands.get('/partner/brands/:id/posts',editor,async (req,res) => {
  await brandAccess(db,req.user,req.params.id,'editorial');
  const {rows} = await db.query(`SELECT ${postFields} FROM brand_posts p JOIN organizations o ON o.id=p.organization_id
    WHERE o.id=$1 AND p.state<>'deleted' ORDER BY p.created_at DESC LIMIT 100`,[req.params.id]);
  res.json(rows.map(row=>({...row,media:previewMedia(row.media)})));
});

async function savePost(req,res) {
  const b = req.body ?? {};
  const state = b.state;
  requireThat(['draft','published'].includes(state) && typeof b.pinned==='boolean',400,'invalid_post');
  const body = typeof b.body==='string' && !b.body.trim() ? '' : text(b.body,3000);
  const publishAt = b.publishAt == null ? null : isoDate(b.publishAt);
  const saved = await transaction(async c => {
    const owner = await brandAccess(c,req.user,req.params.id,'editorial');
    await brandBranch(c,owner.id,b.branchId);
    const media = await mediaIds(c,owner.id,b.media ?? []);
    requireThat(body || media.length,400,'empty_post');
    const id = req.params.post ?? identifier();
    const row = await one(c,`INSERT INTO brand_posts (id,organization_id,branch_id,body,media,state,pinned,publish_at)
      VALUES ($1,$2,$3,$4,$5,$6,$7,CASE WHEN $6='published' THEN coalesce($8,now()) ELSE $8 END)
      ON CONFLICT (id) DO UPDATE SET branch_id=EXCLUDED.branch_id,body=EXCLUDED.body,media=EXCLUDED.media,
        state=EXCLUDED.state,pinned=EXCLUDED.pinned,publish_at=EXCLUDED.publish_at
      WHERE brand_posts.organization_id=$2 AND brand_posts.state<>'deleted'
        AND NOT EXISTS (SELECT 1 FROM feed_promotions f WHERE f.post_id=brand_posts.id
          AND f.state IN ('submitted','approved','active','paused')) RETURNING id`,
      [id,owner.id,b.branchId ?? null,body,media,state,b.pinned,publishAt]);
    requireThat(row,409,'post_unavailable');
    await audit(c,req.user,'brand.post_saved',id);
    return row;
  });
  res.json(saved);
}
brands.post('/partner/brands/:id/posts',editor,savePost);
brands.put('/partner/brands/:id/posts/:post',editor,async (req,res) => {
  const brand = await brandAccess(db,req.user,req.params.id,'editorial');
  requireThat(await one(db,'SELECT 1 FROM brand_posts WHERE id::text=$1 AND organization_id=$2',
    [req.params.post,brand.id]),404,'post_not_found');
  await savePost(req,res);
});
brands.delete('/partner/brands/:id/posts/:post',editor,async (req,res) => {
  await transaction(async c => {
    await brandAccess(c,req.user,req.params.id,'editorial');
    const post = await one(c,`UPDATE brand_posts SET state='deleted' WHERE id::text=$1 AND organization_id=$2 RETURNING id`,
      [req.params.post,req.params.id]);
    requireThat(post,404,'post_not_found');
    await c.query("UPDATE feed_promotions SET state='paused' WHERE post_id=$1 AND state='active'",[post.id]);
    await audit(c,req.user,'brand.post_deleted',post.id);
  });
  res.sendStatus(204);
});

brands.put('/posts/:id/action',client,async (req,res) => {
  const {action,active} = req.body ?? {};
  requireThat(['save','like'].includes(action) && typeof active==='boolean',400,'invalid_input');
  if (active) {
    await db.query(`INSERT INTO post_actions SELECT p.id,$2,$3 FROM brand_posts p JOIN organizations o ON o.id=p.organization_id
      WHERE p.id::text=$1 AND ${publishedPost} ON CONFLICT DO NOTHING`,[req.params.id,req.user.id,action]);
  } else {
    await db.query('DELETE FROM post_actions WHERE post_id::text=$1 AND account_id=$2 AND action=$3',[req.params.id,req.user.id,action]);
  }
  res.sendStatus(204);
});

brands.get('/posts/:id/comments',async (req,res) => {
  res.json((await db.query(`SELECT c.id,c.body,c.created_at AS "createdAt" FROM post_comments c
    JOIN brand_posts p ON p.id=c.post_id JOIN organizations o ON o.id=p.organization_id
    WHERE p.id::text=$1 AND ${publishedPost} ORDER BY c.created_at DESC LIMIT 100`,[req.params.id])).rows);
});

brands.post('/posts/:id/comments',client,async (req,res) => {
  const result = await one(db,`INSERT INTO post_comments (id,post_id,account_id,body)
    SELECT $2,p.id,$3,$4 FROM brand_posts p JOIN organizations o ON o.id=p.organization_id
    WHERE p.id::text=$1 AND ${publishedPost} RETURNING id`,
    [req.params.id,identifier(),req.user.id,text(req.body?.body,1000)]);
  requireThat(result,404,'post_not_found');
  res.status(201).json(result);
});
