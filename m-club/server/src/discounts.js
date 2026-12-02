import { createHash } from 'node:crypto';
import { Router } from 'express';
import { auth } from './auth.js';
import { db, transaction } from './db.js';
import { integer, one, requireThat, text } from './http.js';
import { audit, branchAccess } from './management.js';

export const discounts = Router();
const admin = auth('admin');
const owner = auth('owner','admin');

export const loyaltyTiers = Object.freeze([
  Object.freeze({id:'start',name:'Старт',threshold:0,freeShare:0,paidShare:50}),
  Object.freeze({id:'plus',name:'Плюс',threshold:25000,freeShare:20,paidShare:65}),
  Object.freeze({id:'premium',name:'Премиум',threshold:100000,freeShare:30,paidShare:80}),
  Object.freeze({id:'vip',name:'VIP',threshold:250000,freeShare:40,paidShare:100}),
]);

export function simpleDiscount(amount,points) {
  return Math.floor(amount*points/10000);
}

export function lockLoyalty(c,accountId) {
  return c.query('SELECT pg_advisory_xact_lock(9,hashtext($1::text))',[accountId]);
}

export function quoteToken(row) {
  return createHash('sha256').update(JSON.stringify([row.id,row.amount,row.discount,
    row.applied_basis_points,row.discount_kind,row.loyalty_tier])).digest('hex');
}

async function loyalty(c,clientId) {
  if (!clientId) return {spent:0,active:false,tier:loyaltyTiers[0],next:loyaltyTiers[1]};
  const row = await one(c,`SELECT a.active,
    EXISTS (SELECT 1 FROM entitlements e WHERE e.account_id=a.id AND e.expires_at>clock_timestamp() AND e.commercial) AS member,
    coalesce((SELECT sum(calculation_total) FROM challenges
      WHERE client_id=a.id AND status='confirmed' AND commercial),0)
    +coalesce((SELECT sum(price) FROM shop_orders WHERE account_id=a.id AND status IN ('paid','completed')),0) AS spent
    FROM accounts a WHERE a.id=$1 AND a.role='client'`,[clientId]);
  requireThat(row?.active,401,'invalid_session');
  const spent = Number(row.spent);
  const index = loyaltyTiers.findLastIndex(stage=>spent>=stage.threshold);
  return {spent,active:row.member,tier:loyaltyTiers[index],next:loyaltyTiers[index+1] ?? null};
}

export function loyaltyPrice(basePercent,clubPercent,progress) {
  const base = basePercent*100;
  const maximum = (clubPercent ?? 0)*100;
  if (maximum<=base) return {points:base,kind:'base'};
  const scaled = maximum*(progress.active ? progress.tier.paidShare : progress.tier.freeShare)/100;
  if (!progress.active) {
    const points = Math.max(base,scaled);
    return {points,kind:points===base?'base':'loyalty'};
  }
  const freeVip = Math.max(base,maximum*loyaltyTiers.at(-1).freeShare/100);
  const limit = progress.tier.id==='vip' ? maximum : maximum-1;
  return {points:Math.min(limit,Math.max(scaled,freeVip+1)),kind:'club'};
}

export async function liveDiscount(c,branchId,offerId,clientId) {
  const row = await one(c,`SELECT b.active AND p.active AS active,d.base_percent,published.id AS version_id,
    CASE WHEN b.club_discount_override THEN b.club_discount_percent ELSE published.percent END AS club_percent
    FROM branches b JOIN organizations p ON p.id=b.organization_id CROSS JOIN discount_policy d
    LEFT JOIN LATERAL (SELECT v.id,v.percent FROM offer_versions v JOIN offers o ON o.id=v.offer_id
      WHERE o.branch_id=b.id AND ($2::text IS NULL OR o.id=$2)
      AND v.status='published' AND v.schedule_span @> clock_timestamp()
      ORDER BY o.id LIMIT 1) published ON true WHERE b.id=$1`,[branchId,offerId ?? null]);
  requireThat(row?.active,409,'branch_inactive');
  const progress = await loyalty(c,clientId);
  return {...loyaltyPrice(row.base_percent,row.club_percent,progress),tier:progress.tier.id,versionId:row.version_id};
}

discounts.get('/me/loyalty',auth('client'),async (req,res) => {
  const progress = await loyalty(db,req.user.id);
  const {base_percent:basePercent} = await one(db,'SELECT base_percent FROM discount_policy');
  res.json({...progress,basePercent,tiers:loyaltyTiers});
});

discounts.get('/branches/:branch/discount',async (req,res) => {
  const row = await one(db,`SELECT b.id FROM branches b JOIN organizations o ON o.id=b.organization_id
    WHERE b.id=$1 AND b.active AND o.active`,[req.params.branch]);
  requireThat(row,404,'branch_not_found');
  res.json((await branchDiscounts(db,row.id))[0]);
});

discounts.get('/me/branches/:branch/discount',auth('client'),async (req,res) => {
  const quote = await liveDiscount(db,req.params.branch,req.query.offerId,req.user.id);
  res.json({percent:quote.points/100,tier:quote.tier,kind:quote.kind});
});

async function branchDiscounts(connection,branch = null) {
  return (await connection.query(`SELECT b.id,b.name,b.club_discount_override AS override,
    d.base_percent AS "basePercent",
    CASE WHEN b.club_discount_override THEN b.club_discount_percent ELSE v.percent END AS "clubPercent",
    CASE WHEN b.club_discount_override THEN coalesce(b.club_discount_percent<=d.base_percent,false)
      ELSE EXISTS (SELECT 1 FROM offers o JOIN offer_versions x ON x.offer_id=o.id
        WHERE o.branch_id=b.id AND x.status='published' AND x.schedule_span @> now() AND x.percent<=d.base_percent) END AS warning
    FROM branches b CROSS JOIN discount_policy d LEFT JOIN LATERAL (
      SELECT v.percent FROM offers o JOIN offer_versions v ON v.offer_id=o.id WHERE o.branch_id=b.id
      AND v.status='published' AND v.schedule_span @> now() ORDER BY o.id LIMIT 1
    ) v ON true WHERE ($1::text IS NULL OR b.id=$1) ORDER BY b.name`,[branch])).rows;
}

discounts.get('/admin/discount-policy',admin,async (_req,res) => {
  res.json(await one(db,'SELECT base_percent AS "basePercent" FROM discount_policy'));
});
discounts.put('/admin/discount-policy',admin,async (req,res) => {
  const base = integer(req.body?.basePercent,1,100);
  const reason = text(req.body?.reason,300);
  const result = await transaction(async c => {
    const {base_percent:old} = await one(c,'SELECT base_percent FROM discount_policy FOR UPDATE');
    if (old===base) return {basePercent:base};
    await c.query('UPDATE discount_policy SET base_percent=$1',[base]);
    await c.query(`INSERT INTO discount_policy_history (old_percent,new_percent,actor_id,reason)
      VALUES ($1,$2,$3,$4)`,[old,base,req.user.id,reason]);
    await audit(c,req.user,'discount.base_saved','global',JSON.stringify({old,new:base,reason}));
    return {basePercent:base};
  });
  res.json(result);
});
discounts.get('/admin/discount-policy/history',admin,async (_req,res) => {
  res.json((await db.query(`SELECT h.old_percent AS "oldPercent",h.new_percent AS "newPercent",
    h.changed_at AS "changedAt",h.actor_id AS "actorId",a.email AS author,h.reason
    FROM discount_policy_history h JOIN accounts a ON a.id=h.actor_id ORDER BY h.id DESC LIMIT 100`)).rows);
});
discounts.get('/admin/branch-discounts',admin,async (_req,res) => res.json(await branchDiscounts(db)));
discounts.get('/partner/branches/:branch/discount',owner,async (req,res) => {
  await branchAccess(db,req.user,req.params.branch);
  res.json((await branchDiscounts(db,req.params.branch))[0]);
});
discounts.put('/partner/branches/:branch/discount',owner,async (req,res) => {
  const {clubPercent} = req.body ?? {};
  requireThat(clubPercent!==undefined,400,'invalid_discount');
  const percent = clubPercent===null ? null : integer(clubPercent,1,100);
  const result = await transaction(async c => {
    await branchAccess(c,req.user,req.params.branch);
    const branch = await one(c,'SELECT club_discount_percent,club_discount_override FROM branches WHERE id=$1 FOR UPDATE',[req.params.branch]);
    await c.query('UPDATE branches SET club_discount_override=true,club_discount_percent=$2 WHERE id=$1',
      [req.params.branch,percent]);
    await audit(c,req.user,'discount.club_saved',req.params.branch,JSON.stringify({old:branch.club_discount_percent,new:percent}));
    return (await branchDiscounts(c,req.params.branch))[0];
  });
  res.json(result);
});

discounts.put('/admin/membership-gifts/:account',admin,async (req,res) => {
  const reference = text(req.body?.reference,100);
  const reason = text(req.body?.reason,300);
  const gift = await transaction(async c => {
    const member = await one(c,"SELECT id FROM accounts WHERE id::text=$1 AND role='client' AND active FOR UPDATE",[req.params.account]);
    requireThat(member,404,'account_not_found');
    const inserted = await one(c,`INSERT INTO membership_gifts (reference,account_id,actor_id) VALUES ($1,$2,$3)
      ON CONFLICT DO NOTHING RETURNING account_id`,[reference,member.id,req.user.id]);
    if (!inserted) {
      const saved = await one(c,'SELECT account_id FROM membership_gifts WHERE reference=$1',[reference]);
      requireThat(saved.account_id===member.id,409,'gift_reference_conflict');
    } else {
      await c.query(`INSERT INTO entitlements (account_id,expires_at,commercial)
        VALUES ($1,now()+interval '1 month',true) ON CONFLICT (account_id) DO UPDATE SET
        expires_at=(CASE WHEN entitlements.commercial THEN greatest(entitlements.expires_at,now()) ELSE now() END)
        +interval '1 month',commercial=true`,[member.id]);
      await audit(c,req.user,'membership.gift_granted',member.id,reason);
    }
    return one(c,'SELECT expires_at AS "expiresAt" FROM entitlements WHERE account_id=$1',[member.id]);
  });
  res.json(gift);
});
