import { Router } from 'express';
import { auth, identifier } from './auth.js';
import { db, transaction } from './db.js';
import { one, requireThat, slug, text } from './http.js';
import { audit } from './management.js';
import { brandBranch } from './brand-access.js';
import { mediaIds, previewMedia } from './brands.js';
import { deliverySettings, liveOrFixture } from './ad-settings.js';

export const adCreatives = Router();
const admin=auth('admin');
const projection=`c.id,c.organization_id AS "brandId",c.branch_id AS "branchId",
  c.booking_item_id AS "bookingItemId",c.body,c.active,c.surface,o.name AS brand,o.avatar_id AS "avatarId",
  true AS sponsored, 'Город, выбранный в приложении' AS why,
  (SELECT coalesce(json_agg(json_build_object('id',m.id,'type',m.content_type) ORDER BY x.ord),'[]')
    FROM unnest(c.media) WITH ORDINALITY x(id,ord) JOIN brand_media m ON m.id=x.id) AS media`;
const source=`FROM ad_creatives c JOIN organizations o ON o.id=c.organization_id JOIN branches b ON b.id=c.branch_id`;
adCreatives.get('/ad-slots',async (req,res)=>{
  const {surface,city}=req.query;
  requireThat(['hero','footer','feed'].includes(surface),400,'invalid_ad_surface');
  const cityId=slug(city);
  if (!liveOrFixture() || !(await deliverySettings()).own) return res.json([]);
  res.json((await db.query(`SELECT ${projection} ${source} WHERE c.active AND o.active AND o.verified
    AND b.active AND b.city_id=$1 AND c.surface=$2
    AND (c.booking_item_id IS NULL OR EXISTS (SELECT 1 FROM shop_items WHERE id=c.booking_item_id AND active))
    ORDER BY c.created_at DESC LIMIT 8`,[cityId,surface])).rows);
});
adCreatives.get('/admin/ad-creatives',admin,async (_req,res)=>{
  const {rows}=await db.query(`SELECT ${projection} ${source} ORDER BY c.created_at DESC LIMIT 100`);
  res.json(rows.map(row=>({...row,media:previewMedia(row.media)})));
});
async function save(req,res) {
  const b=req.body ?? {};
  const id=req.params.id ?? identifier();
  const brand=slug(b.brandId);
  const branch=slug(b.branchId);
  requireThat(typeof b.active==='boolean' && ['hero','footer','feed','library'].includes(b.surface),400,'invalid_creative');
  const result=await transaction(async c=>{
    await brandBranch(c,brand,branch);
    const media=await mediaIds(c,brand,b.media ?? []);
    const booking=b.bookingItemId==null?null:await one(c,`SELECT id FROM shop_items WHERE id::text=$1
      AND branch_id=$2 AND active AND booking_minutes IS NOT NULL`,[b.bookingItemId,branch]);
    requireThat(b.bookingItemId==null || booking,400,'invalid_creative');
    if(req.params.id) requireThat(await one(c,'SELECT id FROM ad_creatives WHERE id::text=$1',[id]),404,'creative_not_found');
    const row=await one(c,`INSERT INTO ad_creatives (id,organization_id,branch_id,booking_item_id,body,media,surface,active)
      VALUES ($1,$2,$3,$4,$5,$6,$7,$8) ON CONFLICT (id) DO UPDATE SET organization_id=EXCLUDED.organization_id,
      branch_id=EXCLUDED.branch_id,booking_item_id=EXCLUDED.booking_item_id,body=EXCLUDED.body,
      media=EXCLUDED.media,surface=EXCLUDED.surface,active=EXCLUDED.active RETURNING id`,
    [id,brand,branch,booking?.id ?? null,text(b.body,2000),media,b.surface,b.active && b.surface!=='library']);
    await audit(c,req.user,'advertising.creative_saved',id);
    return row;
  });
  res.status(req.params.id?200:201).json(result);
}
adCreatives.post('/admin/ad-creatives',admin,save);
adCreatives.put('/admin/ad-creatives/:id',admin,save);
adCreatives.patch('/admin/ad-creatives/:id/disable',admin,async (req,res)=>{
  await transaction(async c=>{
    const row=await one(c,'UPDATE ad_creatives SET active=false WHERE id::text=$1 RETURNING id',[req.params.id]);
    requireThat(row,404,'creative_not_found');
    await audit(c,req.user,'advertising.creative_disabled',row.id);
  });
  res.sendStatus(204);
});
