import { createHmac, randomBytes } from 'node:crypto';
import { Router } from 'express';
import QRCode from 'qrcode';
import { rateLimit } from 'express-rate-limit';
import { currentSettings } from './app-settings.js';
import { auth, identifier, tokenHash } from './auth.js';
import { db, transaction } from './db.js';
import { integer, one, requireThat, text } from './http.js';
import { audit, branchAccess } from './management.js';
import { liveDiscount, lockLoyalty, quoteToken, simpleDiscount } from './discounts.js';
import { checkCashierAction, nextReceiptStatus, priceReceipt } from './rules.js';

export const redemptions = Router();
const demo = (req,res,next) => {
  if (process.env.NODE_ENV === 'production' || process.env.MCLUB_DEMO_REDEMPTIONS !== '1') return res.status(404).json({error:'demo_disabled'});
  next();
};
const commercialEnabled = () => process.env.NODE_ENV === 'production'
  || process.env.MCLUB_REAL_REDEMPTIONS === '1';
const channel = (req,res,next) => {
  req.commercial = !/^\/(?:redemptions\/demo\/|partner\/(?:branches\/[^/]+\/)?demo-challenges(?:\/|$))/.test(req.path);
  if (!req.commercial) return demo(req,res,next);
  if (!commercialEnabled()) return res.status(404).json({error:'redemptions_disabled'});
  next();
};

redemptions.get('/capabilities', async (_req,res) => res.json({
  checkoutEnabled:(await currentSettings()).checkoutEnabled,
  commercialQr:commercialEnabled(),
  demoRedemptions:process.env.NODE_ENV !== 'production' && process.env.MCLUB_DEMO_REDEMPTIONS === '1',
}));

const localQrKey = randomBytes(32);
const commercialCode = id => createHmac('sha256', process.env.MCLUB_QR_KEY ?? localQrKey)
  .update('mclub:receipt:' + id).digest().subarray(0,18).toString('base64url');
const requireCheckout = async (_req,_res,next) => {
  requireThat((await currentSettings()).checkoutEnabled,503,'checkout_paused');
  next();
};
const attempts = rateLimit({windowMs:60_000,limit:40,message:{error:'too_many_requests'}});
const summary = row => ({id:row.id,status:row.status,amount:row.amount,discount:row.discount,total:row.amount-row.discount,
  ...(row.commercial ? {percent:row.applied_basis_points == null ? row.applied_percent : row.applied_basis_points/100,
    discountKind:row.discount_kind,tier:row.loyalty_tier,
    ...(row.status === 'reserved' ? {quoteToken:quoteToken(row)} : {})} : {})});

async function currentQuote(c,row,clientId) {
  if (!row.commercial || row.status === 'confirmed') return row;
  const pricing = await liveDiscount(c,row.branch_id,row.checkout_offer_id,clientId);
  return {...row,applied_percent:pricing.points%100===0 ? pricing.points/100 : null,
    applied_basis_points:pricing.points,discount_kind:pricing.kind,loyalty_tier:pricing.tier,
    discount:simpleDiscount(row.amount,pricing.points),version_id:pricing.versionId};
}
const valid = row => row && row.expires_at.getTime() > Date.now();

redemptions.put('/admin/demo-entitlements/:id', demo, auth('admin'), async (req,res) => {
  const days = integer(req.body?.days,1,365);
  await transaction(async c => {
    const account = await one(c,"SELECT id FROM accounts WHERE id::text=$1 AND role='client'",[req.params.id]);
    requireThat(account,404,'account_not_found');
    await c.query(`INSERT INTO entitlements (account_id,expires_at) VALUES ($1,now()+($2*interval '1 day'))
      ON CONFLICT (account_id) DO UPDATE SET expires_at=EXCLUDED.expires_at WHERE NOT entitlements.commercial`,[account.id,days]);
    await audit(c,req.user,'entitlement.demo_granted',account.id,text(req.body.reason));
  });
  res.sendStatus(204);
});

redemptions.get('/me', auth(), (req,res) => res.json(req.user));

redemptions.post(['/partner/branches/:branch/demo-challenges','/partner/branches/:branch/qr-challenges'], channel, auth('cashier'), requireCheckout, async (req,res) => {
  const {offerId,receipt,amount} = req.body ?? {};
  const id = identifier();
  const generatedCode = req.commercial ? commercialCode(id) : randomBytes(18).toString('base64url');
  const row = await transaction(async c => {
    const branch = await branchAccess(c,req.user,req.params.branch);
    const organization = await one(c,'SELECT active FROM organizations WHERE id=$1 FOR SHARE',[branch.organization_id]);
    const locked = await one(c,'SELECT active FROM branches WHERE id=$1 FOR SHARE',[branch.id]);
    requireThat(locked.active && organization.active,409,'branch_inactive');
    const selected = req.commercial && (offerId == null || offerId === '') ? null : text(offerId);
    let price;
    let versionId;
    let percent = null;
    let points = null;
    let kind = null;
    let tier = null;
    if (req.commercial) {
      if (selected) {
        requireThat(await one(c,'SELECT id FROM offers WHERE id=$1 AND branch_id=$2',[selected,branch.id]),404,'offer_not_found');
      }
      const pricing = await liveDiscount(c,branch.id,selected);
      const value = integer(amount,1,100_000_000);
      price = {amount:value,discount:simpleDiscount(value,pricing.points)};
      versionId = pricing.versionId;
      points = pricing.points;
      percent = points%100===0 ? points/100 : null;
      tier = pricing.tier;
      kind = pricing.kind;
    } else {
      const offer = await one(c,`SELECT v.id,v.percent,v.minimum,v.maximum_discount FROM offer_versions v
        JOIN offers o ON o.id=v.offer_id WHERE o.id=$1 AND o.branch_id=$2
        AND v.status='published' AND v.schedule_span @> now() FOR SHARE OF v`,[selected,branch.id]);
      requireThat(offer,404,'offer_not_found');
      price = priceReceipt(amount,offer);
      versionId = offer.id;
    }
    const ref = text(receipt,100);
    const {amount:value,discount} = price;
    if (req.commercial) {
      await c.query('SELECT pg_advisory_xact_lock(1,hashtext($1))',[JSON.stringify([branch.id,ref])]);
      const existing = await one(c,`SELECT * FROM challenges WHERE branch_id=$1 AND receipt=$2
        AND commercial AND status IN ('issued','reserved') AND expires_at>clock_timestamp()`,[branch.id,ref]);
      if (existing) {
        requireThat(existing.cashier_id === req.user.id && existing.checkout_offer_id === selected
          && existing.amount === value && existing.code_hash === tokenHash(commercialCode(existing.id)),409,'receipt_conflict');
        return existing;
      }
    }
    await c.query(`UPDATE challenges SET status='expired' WHERE branch_id=$1 AND receipt=$2
      AND status IN ('issued','reserved') AND expires_at<=clock_timestamp()`,[branch.id,ref]);
    return one(c,`INSERT INTO challenges (id,code_hash,branch_id,version_id,cashier_id,receipt,amount,discount,commercial,checkout_offer_id,applied_percent,discount_kind,applied_basis_points,loyalty_tier)
      VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14) RETURNING *`,
      [id,tokenHash(generatedCode),branch.id,versionId,req.user.id,ref,value,discount,req.commercial,selected,percent,kind,points,tier]);
  });
  const code = row.id === id ? generatedCode : commercialCode(row.id);
  const payload = { ...summary(row), code, expiresAt:row.expires_at };
  if (req.commercial) payload.qrImage = await QRCode.toDataURL('mclub:v1:' + code,{errorCorrectionLevel:'M'});
  res.status(201).json(payload);
});

async function clientChallenge(c, req) {
  const code = text(req.body?.code,24);
  requireThat(/^[A-Za-z0-9_-]{24}$/.test(code),400,'invalid_demo_code');
  const row = await one(c,'SELECT * FROM challenges WHERE code_hash=$1 AND commercial=$2 FOR UPDATE',[tokenHash(code),req.commercial]);
  requireThat(row && (!row.client_id || row.client_id === req.user.id),404,'challenge_not_found');
  if (row.status === 'confirmed' && row.client_id === req.user.id) return row;
  requireThat(valid(row),410,'challenge_expired');
  requireThat(['issued','reserved'].includes(row.status),409,'invalid_transition');
  if (!req.commercial) {
    requireThat(await one(c,'SELECT account_id FROM entitlements WHERE account_id=$1 AND expires_at>now() AND NOT commercial',[req.user.id]),
      403,'entitlement_required');
  }
  return row;
}

redemptions.post(['/redemptions/demo/preview','/redemptions/preview'], channel, auth('client'), attempts, async (req,res) => {
  res.json(summary(await transaction(async c => currentQuote(c,await clientChallenge(c,req),req.user.id))));
});

async function checkCapacity(connection, row, clientId) {
  await connection.query('SELECT pg_advisory_xact_lock($1::bigint)', [row.version_id]);
  const limits = await one(connection,`SELECT total_limit,client_limit,schedule_span @> clock_timestamp() AS active
    FROM offer_versions WHERE id=$1`,[row.version_id]);
  requireThat(limits.active,409,'offer_window_closed');
  if (limits.total_limit === null && limits.client_limit === null) return;
  const used = await one(connection,`SELECT count(*)::int AS total,
    count(*) FILTER (WHERE client_id=$2)::int AS client FROM challenges
    WHERE version_id=$1 AND id<>$3 AND (
      status IN ('confirmed','reversed') OR (status='reserved' AND expires_at>clock_timestamp())
    )`,[row.version_id,clientId,row.id]);
  requireThat(limits.total_limit === null || used.total < limits.total_limit,409,'offer_limit_reached');
  requireThat(limits.client_limit === null || used.client < limits.client_limit,409,'client_limit_reached');
}

redemptions.post(['/redemptions/demo/reserve','/redemptions/reserve'], channel, auth('client'), requireCheckout, attempts, async (req,res) => {
  const row = await transaction(async c => {
    const challenge = await currentQuote(c,await clientChallenge(c,req),req.user.id);
    if (challenge.status !== 'issued') return challenge;
    if (!challenge.commercial) await checkCapacity(c, challenge, req.user.id);
    return one(c,`UPDATE challenges SET status='reserved',client_id=$2,expires_at=now()+interval '120 seconds',
      discount=$3,applied_percent=$4,discount_kind=$5,version_id=$6,applied_basis_points=$7,loyalty_tier=$8 WHERE id=$1 RETURNING *`,
      [challenge.id,req.user.id,challenge.discount,challenge.applied_percent,challenge.discount_kind,challenge.version_id,challenge.applied_basis_points,challenge.loyalty_tier]);
  });
  res.json(summary(row));
});

redemptions.get(['/partner/branches/:branch/demo-challenges','/partner/branches/:branch/qr-challenges'], channel, auth('cashier'), async (req,res) => {
  const branch = await branchAccess(db,req.user,req.params.branch);
  const {rows} = await db.query(`SELECT * FROM challenges WHERE branch_id=$1 AND cashier_id=$2 AND commercial=$3
    AND (confirmed_at>=now()-interval '24 hours' OR expires_at>now()) ORDER BY expires_at DESC LIMIT 100`,[branch.id,req.user.id,req.commercial]);
  res.json(rows.map(summary));
});

redemptions.get('/partner/qr-challenges/:id/quote',channel,auth('cashier'),async (req,res) => {
  const row = await transaction(async c => {
    const challenge = await one(c,`SELECT * FROM challenges WHERE id::text=$1 AND commercial AND cashier_id=$2 FOR UPDATE`,
      [req.params.id,req.user.id]);
    requireThat(challenge,404,'challenge_not_found');
    await branchAccess(c,req.user,challenge.branch_id);
    requireThat(challenge.status==='confirmed' || valid(challenge),410,'challenge_expired');
    requireThat(['reserved','confirmed'].includes(challenge.status),409,'receipt_not_reserved');
    return currentQuote(c,challenge,challenge.client_id);
  });
  res.json(summary(row));
});

redemptions.post(['/partner/demo-challenges/:id/:action','/partner/qr-challenges/:id/:action'], channel, auth('cashier','owner','admin'), async (req,res) => {
  const {id,action} = req.params;
  checkCashierAction(action, req.user.role);
  const result = await transaction(async c => {
    const row = await one(c,`SELECT * FROM challenges WHERE id::text=$1 AND
      ($2 <> 'cashier' OR cashier_id=$3) AND commercial=$4 FOR UPDATE`,[id,req.user.role,req.user.id,req.commercial]);
    requireThat(row,404,'challenge_not_found');
    await branchAccess(c,req.user,row.branch_id);
    const target = nextReceiptStatus(action, row.status, !valid(row));
    if (row.status === target) return row;
    if (row.commercial && row.client_id && ['confirm','reverse'].includes(action)) await lockLoyalty(c,row.client_id);
    let calculation = row;
    if (action === 'confirm') {
      if (row.commercial) {
        calculation = await currentQuote(c,row,row.client_id);
        if (req.body?.quoteToken !== quoteToken(calculation)) return {changedQuote:summary(calculation)};
      } else {
        await checkCapacity(c, row, row.client_id);
        requireThat(await one(c,'SELECT account_id FROM entitlements WHERE account_id=$1 AND expires_at>now() AND NOT commercial',[row.client_id]),
          403,'entitlement_required');
      }
      requireThat(valid(row),410,'challenge_expired');
    }
    const updated = await one(c,`UPDATE challenges SET status=$2,discount=$3,applied_percent=$4,discount_kind=$5,version_id=$6,applied_basis_points=$7,loyalty_tier=$8,
      confirmed_at=CASE WHEN $2='confirmed' THEN now() ELSE confirmed_at END WHERE id=$1 RETURNING *`,
      [row.id,target,calculation.discount,calculation.applied_percent,calculation.discount_kind,calculation.version_id,calculation.applied_basis_points,calculation.loyalty_tier]);
    await audit(c,req.user,'redemption.' + target,row.id,action === 'reverse' ? text(req.body?.reason) : null);
    return updated;
  });
  if (result.changedQuote) return res.status(409).json({error:'quote_changed',quote:result.changedQuote});
  res.json(summary(result));
});
