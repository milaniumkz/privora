import { Router } from 'express';
import { auth } from './auth.js';
import { db, transaction } from './db.js';
import { integer, one, requireThat, text } from './http.js';
import { audit } from './management.js';

export const adSettings = Router();
const defaults = {
  external:false, rewarded:false, yandex:false, admob:false, footer:false, hero:false, feed:false,
  own:false, upsell:true, upsellCooldownHours:24, viewsRequired:3, holdbackPercent:10,
  android:{}, ios:{}, yandexAndroid:{}, yandexIos:{},
};
const formats = ['footer','hero','feed','reward'];
const boolKeys = ['external','rewarded','yandex','admob','footer','hero','feed','own','upsell'];
const admin = auth('admin');
export const advertisingLive = () => process.env.MCLUB_ADS_LIVE==='1';
export const advertisingFixture = () => process.env.NODE_ENV!=='production' && process.env.MCLUB_ADS_TEST==='1';
export const liveOrFixture = () => advertisingLive() || advertisingFixture();

export async function deliverySettings(c = db) {
  const {config} = await one(c,'SELECT config FROM ad_delivery_settings');
  return {...defaults,...config};
}

export async function accessState(c,accountId) {
  const row = await one(c,`SELECT EXISTS (SELECT 1 FROM entitlements WHERE account_id=$1 AND commercial
      AND expires_at>clock_timestamp()) AS member,
    (SELECT max(access_until) FROM reward_attempts WHERE account_id=$1 AND state='activated'
      AND access_until>clock_timestamp()) AS "trialUntil"`,[accountId]);
  return {...row,adFree:row.member || row.trialUntil != null};
}

adSettings.get('/me/ad-delivery',auth('client','guest'),async (req,res) => {
  const platform = ['android','ios'].includes(req.query.platform) ? req.query.platform : null;
  const state = await accessState(db,req.user.id);
  const config = await deliverySettings();
  const privacy = await one(db,'SELECT personalization FROM social_interests WHERE account_id=$1',[req.user.id]);
  const external = Boolean(platform && advertisingLive() && config.external && !state.adFree);
  const slots = {};
  if (external) {
    const yandex = config[platform==='android'?'yandexAndroid':'yandexIos'];
    for (const place of ['footer','hero','feed']) {
      if (!config[place]) continue;
      if (place!=='feed' && config.yandex && yandex[place]) {
        slots[place]={network:'yandex',unit:yandex[place]};
      } else if (config.admob && config[platform][place]) {
        slots[place]={network:'admob',unit:config[platform][place]};
      }
    }
  }
  res.json({...state,upsell:config.upsell && !state.adFree,upsellCooldownHours:config.upsellCooldownHours,
    slots,nonPersonalized:true,own:liveOrFixture() && config.own,
    userPersonalization:privacy?.personalization === true});
});

adSettings.get('/admin/ad-delivery',admin,async (_req,res) => {
  res.json({...await deliverySettings(),live:advertisingLive()});
});
adSettings.put('/admin/ad-delivery',admin,async (req,res) => {
  const patch = req.body?.patch;
  requireThat(patch && typeof patch==='object' && !Array.isArray(patch),400,'invalid_settings');
  const changes = {};
  for (const [key,value] of Object.entries(patch)) {
    if (boolKeys.includes(key)) {
      requireThat(typeof value==='boolean',400,'invalid_settings');
      changes[key]=value;
    } else if (key==='viewsRequired') changes[key]=integer(value,1,20);
    else if (key==='holdbackPercent') changes[key]=integer(value,0,100);
    else if (key==='upsellCooldownHours') changes[key]=integer(value,6,168);
    else if (['android','ios'].includes(key)) {
      requireThat(value && typeof value==='object' && !Array.isArray(value),400,'invalid_settings');
      const entries = {};
      for (const [format,unit] of Object.entries(value)) {
        requireThat(formats.includes(format) && (unit===null || typeof unit==='string' &&
          /^ca-app-pub-\d{16}\/\d{10}$/.test(unit)),400,'invalid_ad_unit');
        if (unit) entries[format]=unit;
      }
      requireThat(new Set(Object.values(entries)).size===Object.keys(entries).length,400,'duplicate_ad_unit');
      changes[key]=entries;
    } else if (['yandexAndroid','yandexIos'].includes(key)) {
      requireThat(value && typeof value==='object' && !Array.isArray(value),400,'invalid_settings');
      changes[key]={};
      for (const [format,unit] of Object.entries(value)) {
        requireThat(['footer','hero'].includes(format) &&
          (unit===null || typeof unit==='string' && /^[a-z0-9_-]{3,120}$/i.test(unit)),400,'invalid_ad_unit');
        if (unit) changes[key][format]=unit;
      }
    } else requireThat(false,400,'invalid_settings');
  }
  const reason = text(req.body?.reason,300);
  const saved = await transaction(async c => {
    await c.query('SELECT id FROM ad_delivery_settings FOR UPDATE');
    const config = {...await deliverySettings(c),...changes};
    const units = [...Object.values(config.android),...Object.values(config.ios),...Object.values(config.yandexAndroid),...Object.values(config.yandexIos)];
    requireThat(new Set(units).size===units.length,400,'duplicate_ad_unit');
    await c.query('UPDATE ad_delivery_settings SET config=$1',[config]);
    await audit(c,req.user,'advertising.delivery_settings','global',reason);
    return config;
  });
  res.json(saved);
});

adSettings.put('/admin/ad-network-totals',admin,async (req,res) => {
  const b=req.body ?? {};
  requireThat(['admob','yandex'].includes(b.network) && ['android','ios'].includes(b.platform) &&
    /^\d{4}-\d\d-\d\d$/.test(b.day ?? '') && /^[A-Z]{3}$/.test(b.currency ?? ''),400,'invalid_report');
  const impressions=integer(b.impressions,0,100000000);
  const clicks=integer(b.clicks,0,impressions);
  const revenue=integer(b.revenueMinor,0,1_000_000_000_000);
  await transaction(async c => {
    await c.query(`INSERT INTO network_ad_totals VALUES ($1,$2,$3,$4,$5,$6,$7)
      ON CONFLICT (day,network,platform,currency) DO UPDATE SET impressions=EXCLUDED.impressions,
      clicks=EXCLUDED.clicks,revenue_minor=EXCLUDED.revenue_minor`,
    [b.day,b.network,b.platform,impressions,clicks,revenue,b.currency]);
    await audit(c,req.user,'advertising.network_totals',b.network,text(b.reason,300));
  });
  res.sendStatus(204);
});
adSettings.get('/admin/ad-outcomes',admin,async (_req,res) => {
  const [networks,partner,cohorts]=await Promise.all([
    db.query(`SELECT network,platform,currency,sum(impressions)::text AS impressions,sum(clicks)::text AS clicks,
      sum(revenue_minor)::text AS "revenueMinor" FROM network_ad_totals WHERE day>=CURRENT_DATE-29 GROUP BY 1,2,3`),
    one(db,`SELECT count(*)::int AS impressions,count(clicked_at)::int AS clicks,
      coalesce(sum(cost),0)::int AS spend FROM feed_ad_views WHERE served_at>=now()-interval '30 days'`),
    db.query(`SELECT eligible,count(*)::int AS accounts,
      count(*) FILTER (WHERE assigned_at<=now()-interval '7 days')::int AS "mature7",
      count(*) FILTER (WHERE assigned_at<=now()-interval '30 days')::int AS "mature30",
      (SELECT count(*)::int FROM reward_attempts t JOIN reward_cohorts c2 ON c2.account_id=t.account_id
        WHERE c2.eligible=c.eligible AND t.state='activated') AS activations,
      count(*) FILTER (WHERE assigned_at<=now()-interval '7 days' AND EXISTS (
        SELECT 1 FROM subscription_payments p WHERE p.account_id=c.account_id AND p.months IS NOT NULL AND p.state='paid'
        AND p.paid_at>=c.assigned_at AND p.paid_at<c.assigned_at+interval '7 days'))::int AS "purchases7",
      count(*) FILTER (WHERE assigned_at<=now()-interval '30 days' AND EXISTS (
        SELECT 1 FROM subscription_payments p WHERE p.account_id=c.account_id AND p.months IS NOT NULL AND p.state='paid'
        AND p.paid_at>=c.assigned_at AND p.paid_at<c.assigned_at+interval '30 days'))::int AS "purchases30",
      count(*) FILTER (WHERE assigned_at<=now()-interval '7 days' AND (EXISTS (
        SELECT 1 FROM challenges q WHERE q.client_id=c.account_id AND q.commercial AND q.status='confirmed'
          AND q.confirmed_at>=c.assigned_at AND q.confirmed_at<c.assigned_at+interval '7 days') OR EXISTS (
        SELECT 1 FROM shop_orders o WHERE o.account_id=c.account_id AND o.booking_confirmed AND o.status='completed'
          AND o.completed_at>=c.assigned_at AND o.completed_at<c.assigned_at+interval '7 days')))::int AS "visited7",
      count(*) FILTER (WHERE assigned_at<=now()-interval '30 days' AND (EXISTS (
        SELECT 1 FROM challenges q WHERE q.client_id=c.account_id AND q.commercial AND q.status='confirmed'
          AND q.confirmed_at>=c.assigned_at AND q.confirmed_at<c.assigned_at+interval '30 days') OR EXISTS (
        SELECT 1 FROM shop_orders o WHERE o.account_id=c.account_id AND o.booking_confirmed AND o.status='completed'
          AND o.completed_at>=c.assigned_at AND o.completed_at<c.assigned_at+interval '30 days')))::int AS "visited30"
    FROM reward_cohorts c GROUP BY eligible`),
  ]);
  res.json({networks:networks.rows,partner,cohorts:cohorts.rows});
});
