import express, { Router } from 'express';
import { auth } from './auth.js';
import { db, transaction } from './db.js';
import { integer, one, requireThat, slug, text } from './http.js';
import { audit, branchAccess } from './management.js';

export const advertising = Router();
const admin = auth('admin');
const columns = 'id,branch_id,title,status,fee,offer_id,starts_at,ends_at,position';
const inventory = `FROM campaigns c JOIN offers o ON o.id=c.offer_id
  JOIN branches b ON b.id=c.branch_id JOIN organizations org ON org.id=b.organization_id`;
const eligibility = `WHERE c.status='active' AND c.banner IS NOT NULL AND b.city_id=$1 AND b.active AND org.active
  AND (c.starts_at IS NULL OR c.starts_at<=now()) AND (c.ends_at IS NULL OR c.ends_at>now())
  AND EXISTS (SELECT 1 FROM offer_versions v WHERE v.offer_id=o.id AND v.status='published' AND v.schedule_span @> now())
  AND (c.fee=0 OR EXISTS (SELECT 1 FROM subscription_payments p WHERE p.campaign_id=c.id AND p.state='paid'))`;
const visible = inventory + ' ' + eligibility;
const day = "(now() AT TIME ZONE 'Asia/Almaty')::date";
const date = value => {
  requireThat(typeof value === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(value)
    && Number.isFinite(Date.parse(value)) && new Date(value).toISOString().slice(0,10) === value,
    400,'invalid_report_period');
  return value;
};

function imageType(buffer) {
  const hex = buffer.subarray(0,8).toString('hex');
  if (hex === '89504e470d0a1a0a') return 'image/png';
  if (hex.startsWith('ffd8ff')) return 'image/jpeg';
  if (buffer.subarray(0,4).toString() === 'RIFF' && buffer.subarray(8,12).toString() === 'WEBP') return 'image/webp';
  return null;
}

advertising.post('/admin/ad-campaigns',admin,async (req,res) => {
  const campaign = await transaction(async c => {
    const branch = await branchAccess(c,req.user,slug(req.body?.branchId));
    const row = await one(c,`INSERT INTO campaigns (branch_id,title) VALUES ($1,$2) RETURNING ${columns}`,
      [branch.id,text(req.body?.title,100)]);
    await audit(c,req.user,'campaign.created',row.id);
    return row;
  });
  res.status(201).json(campaign);
});

advertising.put('/admin/ad-campaigns/:id/banner',admin,
  express.raw({type:['image/png','image/jpeg','image/webp'],limit:'2mb'}),async (req,res) => {
    const type = Buffer.isBuffer(req.body) && req.body.length >= 12 ? imageType(req.body) : null;
    requireThat(type && type === req.get('Content-Type'),400,'invalid_banner_image');
    await transaction(async c => {
      const row = await one(c,'UPDATE campaigns SET banner=$2,banner_type=$3 WHERE id::text=$1 RETURNING id',
        [req.params.id,req.body,type]);
      requireThat(row,404,'campaign_not_found');
      await audit(c,req.user,'campaign.banner_uploaded',row.id);
    });
    res.sendStatus(204);
  });

advertising.patch('/admin/ad-campaigns/:id/placement',admin,async (req,res) => {
  const b = req.body ?? {};
  const offerId = slug(b.offerId);
  const fee = integer(b.fee,0,1_000_000);
  const title = b.title == null ? null : text(b.title,100);
  const position = integer(b.position,0,100);
  const start = b.start ? date(b.start) : null;
  const end = b.end ? date(b.end) : null;
  requireThat(!start || !end || start < end,400,'invalid_report_period');
  const row = await transaction(async c => {
    const campaign = await one(c,'SELECT id,branch_id,fee FROM campaigns WHERE id::text=$1 FOR UPDATE',[req.params.id]);
    requireThat(campaign,404,'campaign_not_found');
    requireThat(await one(c,'SELECT id FROM offers WHERE id=$1 AND branch_id=$2',[offerId,campaign.branch_id]),
      400,'campaign_offer_mismatch');
    if (fee !== campaign.fee) {
      requireThat(!await one(c,`SELECT id FROM subscription_payments WHERE campaign_id=$1
        AND state IN ('creating','unknown','pending','paid')`,[campaign.id]),409,'campaign_price_locked');
    }
    const updated = await one(c,`UPDATE campaigns SET fee=$2,offer_id=$3,position=$4,title=coalesce($7,title),
      starts_at=$5::date::timestamp AT TIME ZONE 'Asia/Almaty',ends_at=$6::date::timestamp AT TIME ZONE 'Asia/Almaty'
      WHERE id=$1 RETURNING ${columns}`,[campaign.id,fee,offerId,position,start,end,title]);
    await audit(c,req.user,'campaign.placement_saved',campaign.id,text(b.reason,300));
    return updated;
  });
  res.json(row);
});

advertising.get('/ads',async (req,res) => {
  const city = slug(req.query.city);
  res.json((await db.query(`SELECT c.id,c.title,c.offer_id AS "offerId" ${visible}
    ORDER BY c.position,c.id LIMIT 5`,[city])).rows);
});

advertising.get('/ads/:id/image',async (req,res) => {
  const row = await one(db,`SELECT c.banner,c.banner_type ${visible} AND c.id::text=$2`,
    [slug(req.query.city),req.params.id]);
  requireThat(row,404,'banner_not_found');
  res.set('Content-Type',row.banner_type).send(row.banner);
});

advertising.post('/ads/:id/events',auth(),async (req,res) => {
  const kind = req.body?.kind;
  requireThat(['view','click'].includes(kind),400,'invalid_ad_event');
  await db.query(`INSERT INTO campaign_events (campaign_id,account_id,day,kind)
    SELECT c.id,$3,${day},kind ${inventory}
    CROSS JOIN unnest(CASE WHEN $4='click' THEN ARRAY['view','click'] ELSE ARRAY['view'] END) AS kinds(kind)
    ${eligibility} AND c.id::text=$2
    ON CONFLICT DO NOTHING`,[slug(req.body?.city),req.params.id,req.user.id,kind]);
  res.sendStatus(204);
});

advertising.get('/ad-campaigns/:id/report',auth('admin','owner'),async (req,res) => {
  const campaign = await one(db,`SELECT ${columns} FROM campaigns WHERE id::text=$1`,[req.params.id]);
  requireThat(campaign,404,'campaign_not_found');
  await branchAccess(db,req.user,campaign.branch_id);
  const today = await one(db,`SELECT (${day}+1)::text AS "end"`);
  const end = date(req.query.end ?? today.end);
  const start = date(req.query.start ?? new Date(Date.parse(end)-30*86400000).toISOString().slice(0,10));
  requireThat(start < end && Date.parse(end)-Date.parse(start) <= 366*86400000,400,'invalid_report_period');
  const report = await db.query(`SELECT day::text, count(*) FILTER (WHERE kind='view')::int AS views,
    count(*) FILTER (WHERE kind='click')::int AS clicks
    FROM campaign_events WHERE campaign_id=$1 AND day>=$2::date AND day<$3::date
    GROUP BY day ORDER BY day`,[campaign.id,start,end]);
  const audience = await one(db,`SELECT count(DISTINCT account_id) FILTER (WHERE kind='view')::int AS reach,
    count(DISTINCT account_id) FILTER (WHERE kind='click')::int AS unique_clickers
    FROM campaign_events WHERE campaign_id=$1 AND day>=$2::date AND day<$3::date`,[campaign.id,start,end]);
  const conversions = await db.query(`SELECT ((q.confirmed_at AT TIME ZONE 'Asia/Almaty')::date)::text AS day,
    count(*)::int AS redemptions, sum(q.discount)::bigint AS savings
    FROM challenges q CROSS JOIN LATERAL (
      SELECT e.campaign_id FROM campaign_events e JOIN campaigns target ON target.id=e.campaign_id
      WHERE e.account_id=q.client_id AND e.kind='click' AND target.branch_id=q.branch_id
        AND e.created_at<=q.confirmed_at AND e.created_at>q.confirmed_at-interval '7 days'
      ORDER BY e.created_at DESC,e.campaign_id DESC LIMIT 1
    ) attribution
    WHERE attribution.campaign_id=$1 AND q.commercial AND q.status='confirmed'
      AND q.confirmed_at>=($2::date::timestamp AT TIME ZONE 'Asia/Almaty')
      AND q.confirmed_at<($3::date::timestamp AT TIME ZONE 'Asia/Almaty')
    GROUP BY 1 ORDER BY 1`,[campaign.id,start,end]);
  const payment = await one(db,`SELECT state,amount,paid_at FROM subscription_payments WHERE campaign_id=$1
    ORDER BY created_at DESC LIMIT 1`,[campaign.id]);
  const days = new Map(report.rows.map(row=>[row.day,{...row,redemptions:0,savings:'0'}]));
  for (const row of conversions.rows) {
    days.set(row.day,{views:0,clicks:0,...days.get(row.day),...row});
  }
  const series = [...days.values()].sort((first,second)=>first.day.localeCompare(second.day));
  const views = series.reduce((sum,row)=>sum+row.views,0);
  const clicks = series.reduce((sum,row)=>sum+row.clicks,0);
  const redemptions = series.reduce((sum,row)=>sum+row.redemptions,0);
  const savings = series.reduce((sum,row)=>sum+BigInt(row.savings),0n).toString();
  const ctr = views ? Math.round(10000*clicks/views)/100 : 0;
  if (req.query.format === 'csv') {
    return res.attachment('campaign-report.csv').type('text/csv').send(
      ['date,views,clicks,redemptions,savings',...series.map(row=>
        [row.day,row.views,row.clicks,row.redemptions,row.savings].join(','))].join('\n')+'\n');
  }
  res.json({campaign,start,end,views,clicks,ctr,redemptions,savings,...audience,payment:payment ?? null,days:series});
});
