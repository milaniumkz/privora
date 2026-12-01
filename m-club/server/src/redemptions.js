import { randomBytes } from 'node:crypto';
import { Router } from 'express';
import { rateLimit } from 'express-rate-limit';
import { auth, identifier, tokenHash } from './auth.js';
import { db, transaction } from './db.js';
import { integer, one, requireThat, text } from './http.js';
import { audit, branchAccess } from './management.js';

export const redemptions = Router();
const demo = (req,res,next) => {
  if (process.env.MCLUB_DEMO_REDEMPTIONS !== '1') return res.status(404).json({error:'demo_disabled'});
  next();
};
const attempts = rateLimit({windowMs:60_000,limit:40,message:{error:'too_many_requests'}});
const summary = row => ({id:row.id,status:row.status,amount:row.amount,discount:row.discount,total:row.amount-row.discount});
const valid = row => row && row.expires_at.getTime() > Date.now();

redemptions.put('/admin/demo-entitlements/:id', demo, auth('admin'), async (req,res) => {
  const days = integer(req.body?.days,1,365);
  await transaction(async c => {
    const account = await one(c,"SELECT id FROM accounts WHERE id::text=$1 AND role='client'",[req.params.id]);
    requireThat(account,404,'account_not_found');
    await c.query(`INSERT INTO entitlements VALUES ($1,now()+($2*interval '1 day'))
      ON CONFLICT (account_id) DO UPDATE SET expires_at=EXCLUDED.expires_at`,[account.id,days]);
    await audit(c,req.user,'entitlement.demo_granted',account.id,text(req.body.reason));
  });
  res.sendStatus(204);
});

redemptions.get('/me', auth(), (req,res) => res.json(req.user));

redemptions.post('/partner/branches/:branch/demo-challenges', demo, auth('cashier'), async (req,res) => {
  const {offerId,receipt,amount} = req.body ?? {};
  const code = randomBytes(18).toString('base64url');
  const id = identifier();
  const row = await transaction(async c => {
    const branch = await branchAccess(c,req.user,req.params.branch);
    const organization = await one(c,'SELECT active FROM organizations WHERE id=$1 FOR SHARE',[branch.organization_id]);
    const locked = await one(c,'SELECT active FROM branches WHERE id=$1 FOR SHARE',[branch.id]);
    requireThat(locked.active && organization.active,409,'branch_inactive');
    const offer = await one(c,`SELECT v.id,v.percent,v.minimum,v.maximum_discount FROM offer_versions v
      JOIN offers o ON o.id=v.offer_id JOIN organizations p ON p.id=$3
      WHERE o.id=$1 AND o.branch_id=$2 AND v.status='published' AND p.active FOR SHARE OF v`,
      [text(offerId),branch.id,branch.organization_id]);
    requireThat(offer,404,'offer_not_found');
    const ref = text(receipt,100);
    const value = integer(amount,1,100000000);
    requireThat(value >= offer.minimum,422,'minimum_not_met');
    const discount = Math.min(Math.floor(value * offer.percent / 100),offer.maximum_discount ?? value);
    await c.query(`UPDATE challenges SET status='expired' WHERE branch_id=$1 AND receipt=$2
      AND status IN ('issued','reserved') AND expires_at<=now()`,[branch.id,ref]);
    return one(c,`INSERT INTO challenges (id,code_hash,branch_id,version_id,cashier_id,receipt,amount,discount)
      VALUES ($1,$2,$3,$4,$5,$6,$7,$8) RETURNING *`,
      [id,tokenHash(code),branch.id,offer.id,req.user.id,ref,value,discount]);
  });
  res.status(201).json({...summary(row),code,expiresAt:row.expires_at});
});

async function clientChallenge(c, req) {
  const code = text(req.body?.code,24);
  requireThat(/^[A-Za-z0-9_-]{24}$/.test(code),400,'invalid_demo_code');
  const row = await one(c,'SELECT * FROM challenges WHERE code_hash=$1 FOR UPDATE',[tokenHash(code)]);
  requireThat(row && (!row.client_id || row.client_id === req.user.id),404,'challenge_not_found');
  if (row.status === 'confirmed' && row.client_id === req.user.id) return row;
  requireThat(valid(row),410,'challenge_expired');
  requireThat(['issued','reserved'].includes(row.status),409,'invalid_transition');
  requireThat(await one(c,'SELECT account_id FROM entitlements WHERE account_id=$1 AND expires_at>now()',[req.user.id]),
    403,'entitlement_required');
  return row;
}

redemptions.post('/redemptions/demo/preview', demo, auth('client'), attempts, async (req,res) => {
  res.json(summary(await transaction(c => clientChallenge(c,req))));
});

redemptions.post('/redemptions/demo/reserve', demo, auth('client'), attempts, async (req,res) => {
  const row = await transaction(async c => {
    const challenge = await clientChallenge(c,req);
    if (challenge.status !== 'issued') return challenge;
    return one(c,`UPDATE challenges SET status='reserved',client_id=$2,expires_at=now()+interval '120 seconds'
      WHERE id=$1 RETURNING *`,[challenge.id,req.user.id]);
  });
  res.json(summary(row));
});

redemptions.get('/partner/branches/:branch/demo-challenges', demo, auth('cashier'), async (req,res) => {
  const branch = await branchAccess(db,req.user,req.params.branch);
  const {rows} = await db.query(`SELECT * FROM challenges WHERE branch_id=$1 AND cashier_id=$2
    AND (confirmed_at>=now()-interval '24 hours' OR expires_at>now()) ORDER BY expires_at DESC LIMIT 100`,[branch.id,req.user.id]);
  res.json(rows.map(summary));
});

redemptions.post('/partner/demo-challenges/:id/:action', demo, auth('cashier','owner','admin'), async (req,res) => {
  const {id,action} = req.params;
  requireThat(['confirm','cancel','reverse'].includes(action),404,'action_not_found');
  requireThat(action === 'reverse' ? req.user.role !== 'cashier' : req.user.role === 'cashier',403,'forbidden');
  const result = await transaction(async c => {
    const row = await one(c,`SELECT * FROM challenges WHERE id::text=$1 AND
      ($2 <> 'cashier' OR cashier_id=$3) FOR UPDATE`,[id,req.user.role,req.user.id]);
    requireThat(row,404,'challenge_not_found');
    await branchAccess(c,req.user,row.branch_id);
    const target = {confirm:'confirmed',cancel:'cancelled',reverse:'reversed'}[action];
    if (row.status === target) return row;
    if (action === 'reverse') {
      requireThat(row.status === 'confirmed',409,'invalid_transition');
    } else if (action === 'cancel') {
      requireThat(['issued','reserved'].includes(row.status),409,'invalid_transition');
    } else {
      requireThat(valid(row),410,'challenge_expired');
      requireThat(row.status === 'reserved',409,'invalid_transition');
      requireThat(await one(c,'SELECT account_id FROM entitlements WHERE account_id=$1 AND expires_at>now()',[row.client_id]),
        403,'entitlement_required');
    }
    const updated = await one(c,`UPDATE challenges SET status=$2,
      confirmed_at=CASE WHEN $2='confirmed' THEN now() ELSE confirmed_at END WHERE id=$1 RETURNING *`,[row.id,target]);
    await audit(c,req.user,'redemption.' + target,row.id,action === 'reverse' ? text(req.body?.reason) : null);
    return updated;
  });
  res.json(summary(result));
});
