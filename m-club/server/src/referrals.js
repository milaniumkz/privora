import { Router } from 'express';
import { createHmac } from 'node:crypto';
import { auth } from './auth.js';
import { db } from './db.js';
import { one } from './http.js';

export const referrals = Router();
referrals.get('/me/referrals',auth('client'),async (req,res) => {
  const row = await one(db,`SELECT (SELECT count(*)::int FROM referral_identities WHERE invited_by=$1) AS credited,
    (SELECT count(*)::int FROM referral_rewards WHERE account_id=$1) AS rewards`,[req.user.id]);
  res.json({code:req.user.id,...row,goal:10});
});

export async function creditRegistration(c,phone,accountId,code,isNew) {
  const digest = createHmac('sha256',process.env.MCLUB_PHONE_CODE_KEY).update('referral-phone:' + phone).digest('hex');
  const invite = isNew && typeof code==='string' && code!==accountId ? await one(c,
    "SELECT id FROM accounts WHERE id::text=$1 AND role='client' AND active AND phone IS NOT NULL FOR UPDATE",[code]) : null;
  const inserted = await one(c,`INSERT INTO referral_identities (phone_key,account_id,invited_by)
    VALUES ($1,$2,$3) ON CONFLICT DO NOTHING RETURNING invited_by`,[digest,accountId,invite?.id ?? null]);
  if (!inserted?.invited_by) return;
  const {count} = await one(c,'SELECT count(*)::int FROM referral_identities WHERE invited_by=$1',[invite.id]);
  if (count%10!==0 || !await one(c,`INSERT INTO referral_rewards VALUES ($1,$2)
    ON CONFLICT DO NOTHING RETURNING milestone`,[invite.id,count])) return;
  await c.query(`INSERT INTO entitlements (account_id,expires_at,commercial) VALUES ($1,now()+interval '1 month',true)
    ON CONFLICT (account_id) DO UPDATE SET expires_at=CASE WHEN entitlements.commercial
    THEN greatest(entitlements.expires_at,now()) ELSE now() END+interval '1 month',commercial=true`,[invite.id]);
}
