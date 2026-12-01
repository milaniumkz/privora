import { Router } from 'express';
import { auth } from './auth.js';
import { db } from './db.js';
import { one, requireThat } from './http.js';
import { catalogBounds } from './rules.js';

export const catalog = Router();
const categories = ['coffee','beauty','auto'];
const visible = `FROM offers o JOIN offer_versions v ON v.offer_id=o.id
  JOIN branches b ON b.id=o.branch_id JOIN organizations p ON p.id=b.organization_id CROSS JOIN discount_policy dp
  WHERE v.status='published' AND v.schedule_span @> now() AND b.active AND p.active`;
const fields = `o.id,v.category,v.description,v.terms,v.restrictions,v.image,
  coalesce(CASE WHEN b.club_discount_override THEN b.club_discount_percent ELSE v.percent END,dp.base_percent) AS percent,
  dp.base_percent AS "basePercent",
  CASE WHEN b.club_discount_override THEN b.club_discount_percent ELSE v.percent END AS "clubPercent",v.minimum,v.maximum_discount AS "maximumDiscount",v.starts_at AS "startsAt",v.ends_at AS "endsAt",
  b.id AS "branchId",p.id AS "brandId",b.name,b.city_id AS "cityId",b.address,b.hours,b.phone,
  b.x::float,b.y::float,b.latitude,b.longitude`;

catalog.get('/cities', async (_req,res) => {
  res.json((await db.query('SELECT id,name FROM cities ORDER BY id')).rows);
});

catalog.get('/offers', async (req,res) => {
  const {city,category,bbox} = req.query;
  requireThat(city === undefined || typeof city === 'string', 400, 'invalid_city');
  requireThat(category === undefined || categories.includes(category), 400, 'invalid_category');
  const bounds = catalogBounds(bbox);
  const {rows} = await db.query(`SELECT ${fields} ${visible}
    AND ($1::text IS NULL OR b.city_id=$1) AND ($2::text IS NULL OR v.category=$2)
    AND b.x BETWEEN $3 AND $5 AND b.y BETWEEN $4 AND $6 ORDER BY o.id`, [city ?? null,category ?? null,...bounds]);
  res.json(rows);
});

catalog.get('/offers/:id', async (req,res) => {
  const offer = await one(db, `SELECT ${fields} ${visible} AND o.id=$1`, [req.params.id]);
  requireThat(offer,404,'offer_not_found');
  res.json(offer);
});

catalog.get('/me/favorites', auth(), async (req,res) => {
  res.json((await db.query(`SELECT ${fields} ${visible}
    AND EXISTS (SELECT 1 FROM favorites f WHERE f.account_id=$1 AND f.offer_id=o.id) ORDER BY o.id`, [req.user.id])).rows);
});

catalog.put('/me/favorites/:id', auth(), async (req,res) => {
  const offer = await one(db, `SELECT o.id ${visible} AND o.id=$1`, [req.params.id]);
  requireThat(offer,404,'offer_not_found');
  await db.query('INSERT INTO favorites VALUES ($1,$2) ON CONFLICT DO NOTHING',[req.user.id,offer.id]);
  res.sendStatus(204);
});

catalog.delete('/me/favorites/:id', auth(), async (req,res) => {
  await db.query('DELETE FROM favorites WHERE account_id=$1 AND offer_id=$2',[req.user.id,req.params.id]);
  res.sendStatus(204);
});
