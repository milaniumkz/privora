import { Router } from 'express';
import { auth, identifier, tokenHash } from './auth.js';
import { db, transaction } from './db.js';
import { integer, one, requireThat, slug, text } from './http.js';
import { audit } from './management.js';
import { brandAccess, brandBranch, isoDate, publishedPost } from './brand-access.js';
import { mediaIds, postProjection, previewMedia } from './brands.js';
import { visitLedger } from './visits.js';
import { bankReady } from './kaspi/subscriptions.js';
import { liveOrFixture } from './ad-settings.js';
import { production } from './email-auth.js';

export const feed = Router();
const staff = auth('owner','cashier','admin');
const viewer = auth('client','guest');
const client = auth('client');
const admin = auth('admin');
const interests = ['coffee','beauty','auto','family','sport','food','culture','shopping'];
const day = "(now() AT TIME ZONE 'Asia/Almaty')::date";
const unitCost = 1;

function strings(value, max, allowed) {
  requireThat(Array.isArray(value) && value.length<=max && new Set(value).size===value.length &&
    value.every(word=>typeof word==='string' && allowed(word)),400,'invalid_audience');
  return value;
}
const validInterests = input => strings(input,interests.length,word=>interests.includes(word));
const districtNames = input => strings(input,20,word=>word.trim()===word && word.length>0 && word.length<=100);

feed.get('/feed/districts',async (req,res) => {
  const {rows} = await db.query('SELECT DISTINCT district FROM branches WHERE city_id=$1 AND active AND district IS NOT NULL ORDER BY district',
    [slug(req.query.city)]);
  res.json(rows.map(row=>row.district));
});
feed.put('/admin/branches/:id/district',admin,async (req,res) => {
  const district = req.body?.district == null ? null : text(req.body.district,100);
  await transaction(async c => {
    const row = await one(c,'UPDATE branches SET district=$2 WHERE id=$1 RETURNING id',[req.params.id,district]);
    requireThat(row,404,'branch_not_found');
    await audit(c,req.user,'branch.district_saved',row.id,district);
  });
  res.sendStatus(204);
});
feed.get('/me/feed/preferences',viewer,async (req,res) => {
  res.json(await one(db,'SELECT personalization,interests,district FROM social_interests WHERE account_id=$1',[req.user.id])
    ?? {personalization:true,interests:[],district:null});
});
feed.put('/me/feed/preferences',viewer,async (req,res) => {
  const b = req.body ?? {};
  requireThat(typeof b.personalization==='boolean',400,'invalid_input');
  const district = b.district==null ? null : text(b.district,100);
  const selection = validInterests(b.interests);
  if (district) {
    requireThat(await one(db,'SELECT 1 FROM branches WHERE city_id=$1 AND district=$2 AND active LIMIT 1',
      [slug(b.city),district]),400,'invalid_audience');
  }
  await db.query(`INSERT INTO social_interests VALUES ($1,$2,$3,$4)
    ON CONFLICT (account_id) DO UPDATE SET personalization=EXCLUDED.personalization,
      interests=EXCLUDED.interests,district=EXCLUDED.district`,[req.user.id,b.personalization,selection,district]);
  res.sendStatus(204);
});

async function eligiblePromotion(c,user,city,prefs) {
  const personalization = prefs?.personalization === true && prefs.interests.length>0;
  const applicable = await c.query(`WITH preferred AS (
    SELECT unnest($3::text[]) AS category
    UNION SELECT DISTINCT v.category FROM offer_versions v JOIN offers x ON x.id=v.offer_id JOIN branches b ON b.id=x.branch_id
      WHERE $6::boolean AND v.status='published' AND v.schedule_span @> now() AND b.active AND (
      b.organization_id IN (SELECT organization_id FROM brand_follows WHERE account_id=$1)
      OR b.organization_id IN (SELECT p.organization_id FROM post_actions a JOIN brand_posts p ON p.id=a.post_id
        JOIN organizations o ON o.id=p.organization_id WHERE a.account_id=$1 AND a.action='save' AND ${publishedPost}))
  ) SELECT f.id, (SELECT count(*) FROM unnest(f.interests) target WHERE target IN (SELECT category FROM preferred)) AS relevance
    FROM feed_promotions f JOIN branches b ON b.id=f.branch_id JOIN organizations org ON org.id=f.organization_id
    WHERE f.city_id=$2 AND f.state='active' AND b.active AND org.active AND org.verified AND b.city_id=f.city_id
    AND now()>=f.starts_at AND now()<f.ends_at
    AND (f.manual_paid_at IS NOT NULL OR EXISTS (SELECT 1 FROM subscription_payments sp WHERE sp.promotion_id=f.id AND sp.state='paid'))
    AND (cardinality(f.districts)=0 OR $4=ANY(f.districts))
    AND (cardinality(f.interests)=0 OR f.interests && ARRAY(SELECT category FROM preferred))
    AND NOT EXISTS (SELECT 1 FROM feed_hidden_ads WHERE account_id=$1 AND promotion_id=f.id)
    AND (f.post_id IS NULL OR EXISTS (SELECT 1 FROM brand_posts p JOIN organizations o ON o.id=p.organization_id
      WHERE p.id=f.post_id AND ${publishedPost}))
    AND (f.booking_item_id IS NULL OR EXISTS (SELECT 1 FROM shop_items i WHERE i.id=f.booking_item_id AND i.active AND i.booking_minutes IS NOT NULL))
    AND EXISTS (SELECT 1 WHERE (SELECT count(*) FROM feed_ad_views v WHERE v.promotion_id=f.id AND v.day=${day} AND v.account_id=$1)<2)
    AND coalesce((SELECT sum(cost) FROM feed_ad_views WHERE promotion_id=f.id),0)+$5<=f.total_budget
    AND coalesce((SELECT sum(cost) FROM feed_ad_views WHERE promotion_id=f.id AND day=${day}),0)+$5<=f.daily_budget
    ORDER BY relevance DESC,f.created_at DESC LIMIT 15`,[user.id,city,personalization ? prefs.interests : [],prefs?.district ?? null,unitCost,personalization]);
  for (const {id,relevance} of applicable.rows) {
    const locked = await one(c,`SELECT f.* FROM feed_promotions f JOIN branches b ON b.id=f.branch_id
      JOIN organizations o ON o.id=f.organization_id
      WHERE f.id=$1 AND f.state='active' AND b.active AND o.active AND o.verified AND b.city_id=f.city_id
      AND now()>=f.starts_at AND now()<f.ends_at FOR UPDATE OF f SKIP LOCKED`,[id]);
    if (!locked) continue;
    const capacity = await one(c,`SELECT coalesce(sum(cost),0)+$2<=$3 AS total,
      coalesce(sum(cost) FILTER (WHERE day=${day}),0)+$2<=$4 AS daily,
      count(*) FILTER (WHERE day=${day} AND account_id=$5)<2 AS frequency
      FROM feed_ad_views WHERE promotion_id=$1`,[id,unitCost,locked.total_budget,locked.daily_budget,user.id]);
    if (!capacity.total || !capacity.daily || !capacity.frequency) continue;
    const view = await one(c,`INSERT INTO feed_ad_views (id,promotion_id,account_id,day,cost)
      VALUES ($1,$2,$3,${day},$4) RETURNING id`,[identifier(),id,user.id,unitCost]);
    return card(c,locked,{viewId:view.id,why:Number(relevance)>0 ? 'Город и интересы' : 'Город, указанный в приложении'});
  }
  return null;
}

async function card(c,f,extra = {}) {
  const row = await one(c,`SELECT o.name AS brand,o.avatar_id AS "avatarId",
    coalesce(p.body,$3) AS body,
    (SELECT coalesce(json_agg(json_build_object('id',m.id,'type',m.content_type) ORDER BY x.ord),'[]')
      FROM unnest(coalesce(p.media,$4)) WITH ORDINALITY x(id,ord) JOIN brand_media m ON m.id=x.id) AS media
    FROM organizations o LEFT JOIN brand_posts p ON p.id=$2 WHERE o.id=$1`,[f.organization_id,f.post_id,f.body,f.media]);
  return {...row,id:f.id,brandId:f.organization_id,branchId:f.branch_id,bookingItemId:f.booking_item_id,
    objective:f.objective,sponsored:true,...extra};
}

feed.post('/feed',viewer,async (req,res) => {
  const city = slug(req.body?.city);
  const following = req.body?.mode==='following';
  requireThat(following || req.body?.mode==='city',400,'invalid_feed_mode');
  const result = await transaction(async c => {
    const {rows} = await c.query(`SELECT ${postProjection},false AS sponsored,
      EXISTS (SELECT 1 FROM post_actions WHERE post_id=p.id AND account_id=$2 AND action='like') AS liked,
      EXISTS (SELECT 1 FROM post_actions WHERE post_id=p.id AND account_id=$2 AND action='save') AS saved
      FROM brand_posts p JOIN organizations o ON o.id=p.organization_id WHERE ${publishedPost}
      AND (CASE WHEN $3 THEN EXISTS (SELECT 1 FROM brand_follows WHERE organization_id=o.id AND account_id=$2)
        ELSE EXISTS (SELECT 1 FROM branches b WHERE b.organization_id=o.id AND b.active AND b.city_id=$1
          AND (p.branch_id IS NULL OR p.branch_id=b.id)) END)
      ORDER BY p.publish_at DESC LIMIT 40`,[city,req.user.id,following]);
    if (rows.length) await c.query(`INSERT INTO organic_views SELECT id,$2,${day}
      FROM unnest($1::uuid[]) id ON CONFLICT DO NOTHING`,[rows.map(row=>row.id),req.user.id]);
    if (!following) {
      const prefs = await one(c,'SELECT * FROM social_interests WHERE account_id=$1',[req.user.id]);
      const ad = liveOrFixture() ? await eligiblePromotion(c,req.user,city,prefs) : null;
      if (ad) rows.splice(Math.min(2,rows.length),0,ad);
    }
    return rows;
  });
  res.json(result);
});
feed.post('/feed/ad-views/:id/click',viewer,async (req,res) => {
  const view = await one(db,`UPDATE feed_ad_views SET clicked_at=coalesce(clicked_at,now())
    WHERE id::text=$1 AND account_id=$2 AND served_at>=now()-interval '7 days' RETURNING id`,[req.params.id,req.user.id]);
  requireThat(view,404,'ad_view_not_found');
  res.sendStatus(204);
});
feed.post('/feed/ad-views/:id/claim',client,async (req,res) => {
  const guestToken = req.body?.guestToken;
  requireThat(typeof guestToken==='string' && /^[A-Za-z0-9_-]{43}$/.test(guestToken),400,'invalid_session');
  await db.query(`UPDATE feed_ad_views v SET account_id=$2 FROM sessions s JOIN accounts a ON a.id=s.account_id
    WHERE v.id::text=$1 AND v.account_id=s.account_id AND s.token_hash=$3 AND s.expires_at>now()
      AND a.role='guest' AND a.active AND v.clicked_at>=now()-interval '7 days'`,
  [req.params.id,req.user.id,tokenHash(guestToken)]);
  res.sendStatus(204);
});
feed.put('/feed/ad-views/:id/hide',viewer,async (req,res) => {
  const view = await one(db,'SELECT promotion_id FROM feed_ad_views WHERE id::text=$1 AND account_id=$2',[req.params.id,req.user.id]);
  requireThat(view,404,'ad_view_not_found');
  await db.query('INSERT INTO feed_hidden_ads VALUES ($1,$2) ON CONFLICT DO NOTHING',[view.promotion_id,req.user.id]);
  res.sendStatus(204);
});

feed.get('/partner/brands/:id/promotions',staff,async (req,res) => {
  await brandAccess(db,req.user,req.params.id,'advertising');
  const {rows} = await db.query(`SELECT f.*, EXiSTS (SELECT 1 FROM subscription_payments p WHERE p.promotion_id=f.id AND p.state='paid') AS bank_paid
    FROM feed_promotions f WHERE organization_id=$1 ORDER BY created_at DESC LIMIT 100`,[req.params.id]);
  res.json({campaigns:rows,bankAvailable:await bankReady(),costPerImpression:unitCost});
});

feed.post('/partner/brands/:id/promotions',staff,async (req,res) => {
  const b = req.body ?? {};
  const city = slug(b.cityId);
  const objective = b.objective;
  requireThat(['profile','booking','visit'].includes(objective),400,'invalid_objective');
  const from = isoDate(b.startsAt), to = isoDate(b.endsAt);
  requireThat(from<to && to>Date.now() && to-from<=366*86400000,400,'invalid_campaign_period');
  const daily = integer(b.dailyBudget,1,1000000);
  const total = integer(b.totalBudget,daily,1000000);
  const districts = districtNames(b.districts ?? []);
  const audience = validInterests(b.interests ?? []);
  const result = await transaction(async c => {
    const org = await brandAccess(c,req.user,req.params.id,'advertising');
    const branch = await brandBranch(c,org.id,slug(b.branchId));
    requireThat(branch.city_id===city,400,'invalid_audience');
    const valid = await one(c,`SELECT count(DISTINCT district)::int AS count FROM branches
      WHERE city_id=$1 AND active AND district=ANY($2::text[])`,[city,districts]);
    requireThat(valid.count===districts.length,400,'invalid_audience');
    let post = null;
    if (b.postId) {
      post = await one(c,`SELECT p.id FROM brand_posts p JOIN organizations o ON o.id=p.organization_id
        WHERE p.id::text=$1 AND o.id=$2 AND (p.branch_id IS NULL OR p.branch_id=$3) AND ${publishedPost}`,
      [b.postId,org.id,branch.id]);
      requireThat(post,404,'post_not_found');
    }
    let booking = null;
    if (b.bookingItemId != null || objective==='booking') {
      booking = await one(c,'SELECT id FROM shop_items WHERE id::text=$1 AND branch_id=$2 AND active AND booking_minutes IS NOT NULL',
        [b.bookingItemId,branch.id]);
      requireThat(booking,400,'booking_item_required');
    }
    const body = post ? null : text(b.body,3000);
    const media = post ? [] : await mediaIds(c,org.id,b.media ?? []);
    const id = identifier();
    const row = await one(c,`INSERT INTO feed_promotions
      (id,organization_id,branch_id,city_id,post_id,booking_item_id,body,media,objective,districts,interests,starts_at,ends_at,daily_budget,total_budget)
      VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15) RETURNING *`,
    [id,org.id,branch.id,city,post?.id ?? null,booking?.id ?? null,body,media,objective,districts,audience,from,to,daily,total]);
    await audit(c,req.user,'promotion.created',id);
    return row;
  });
  res.status(201).json(result);
});

async function lockPromotion(c,req) {
  const row = await one(c,'SELECT * FROM feed_promotions WHERE id::text=$1 FOR UPDATE',[req.params.id]);
  requireThat(row,404,'campaign_not_found');
  await brandAccess(c,req.user,row.organization_id,'advertising');
  return row;
}
feed.get('/partner/promotions/:id/preview',staff,async (req,res) => {
  const row = await one(db,'SELECT * FROM feed_promotions WHERE id::text=$1',[req.params.id]);
  requireThat(row,404,'campaign_not_found');
  await brandAccess(db,req.user,row.organization_id,'advertising');
  const preview = await card(db,row);
  res.json({...preview,media:previewMedia(preview.media)});
});
feed.patch('/partner/promotions/:id/state',staff,async (req,res) => {
  const target = req.body?.state;
  const result = await transaction(async c => {
    const row = await lockPromotion(c,req);
    const paid = row.manual_paid_at || await one(c,"SELECT id FROM subscription_payments WHERE promotion_id=$1 AND state='paid'",[row.id]);
    const canChange = target==='submitted' && row.state==='draft' || target==='paused' && row.state==='active'
      || target==='active' && ['approved','paused'].includes(row.state) && paid && row.ends_at>Date.now();
    requireThat(canChange,409,'invalid_campaign_transition');
    const changed = await one(c,'UPDATE feed_promotions SET state=$2 WHERE id=$1 RETURNING *',[row.id,target]);
    await audit(c,req.user,'promotion.state_changed',row.id,target);
    return changed;
  });
  res.json(result);
});
feed.get('/admin/feed-promotions',admin,async (_req,res) => {
  res.json((await db.query('SELECT * FROM feed_promotions ORDER BY created_at DESC LIMIT 100')).rows);
});
feed.patch('/admin/feed-promotions/:id/moderate',admin,async (req,res) => {
  const {approved} = req.body ?? {};
  requireThat(typeof approved==='boolean',400,'invalid_status');
  const reason = text(req.body.reason,500);
  await transaction(async c => {
    const row = await lockPromotion(c,req);
    requireThat(row.state==='submitted',409,'invalid_campaign_transition');
    await c.query('UPDATE feed_promotions SET state=$2,moderation_reason=$3 WHERE id=$1',
      [row.id,approved?'approved':'rejected',reason]);
    await audit(c,req.user,'promotion.moderated',row.id,reason);
  });
  res.sendStatus(204);
});
feed.post('/admin/feed-promotions/:id/manual-payment',admin,async (req,res) => {
  const reference = text(req.body?.reference,200);
  await transaction(async c => {
    await c.query('SELECT pg_advisory_xact_lock_shared(7,1)');
    requireThat(!await bankReady(c),409,'bank_payment_available');
    const row = await lockPromotion(c,req);
    if (row.manual_paid_at && row.payment_reference===reference) return;
    requireThat(row.state==='approved' && !row.manual_paid_at && !await one(c,`SELECT id FROM subscription_payments
      WHERE promotion_id=$1 AND state IN ('creating','unknown','pending','paid')`,[row.id]),409,'invalid_campaign_transition');
    await c.query('UPDATE feed_promotions SET manual_paid_at=now(),payment_reference=$2 WHERE id=$1',[row.id,reference]);
    await audit(c,req.user,'promotion.manual_payment_confirmed',row.id,reference);
  });
  res.sendStatus(204);
});

feed.get('/partner/promotions/:id/report',staff,async (req,res) => {
  const row = await one(db,'SELECT * FROM feed_promotions WHERE id::text=$1',[req.params.id]);
  requireThat(row,404,'campaign_not_found');
  await brandAccess(db,req.user,row.organization_id,'advertising');
  res.json(await one(db,`WITH report AS (
    SELECT count(*)::int AS "paidViews",count(clicked_at)::int AS clicks,coalesce(sum(cost),0)::int AS spend
    FROM feed_ad_views WHERE promotion_id=$1
  ), attribution AS (
    SELECT CASE WHEN v.kind='booking' THEN v.ad_view_id ELSE (
      SELECT a.id FROM feed_ad_views a JOIN feed_promotions f ON f.id=a.promotion_id
      WHERE a.account_id=v.account_id AND f.branch_id=v.branch_id AND a.clicked_at<=v.at
        AND a.clicked_at>=v.at-interval '7 days' ORDER BY a.clicked_at DESC LIMIT 1) END AS view_id
    FROM (${visitLedger}) v WHERE v.branch_id=$3 AND (NOT $4 OR v.commercial)
  )
  SELECT report.*,
    (SELECT count(*)::int FROM organic_views WHERE post_id=$2) AS "organicViews",
    (SELECT count(*)::int FROM shop_orders s JOIN feed_ad_views a ON a.id=s.ad_view_id WHERE a.promotion_id=$1
      AND s.booking_confirmed AND s.status<>'cancelled') AS bookings,
    (SELECT count(*)::int FROM attribution t JOIN feed_ad_views a ON a.id=t.view_id WHERE a.promotion_id=$1) AS visits
  FROM report`,[row.id,row.post_id,row.branch_id,production()]));
});
