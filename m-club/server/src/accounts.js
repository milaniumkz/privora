import { Router } from 'express';
import { rateLimit } from 'express-rate-limit';
import { auth, identifier, passwordHash, session, verifyPassword } from './auth.js';
import { db, transaction } from './db.js';
import { one, requireThat, text } from './http.js';
import { beginEmailChallenge, finishEmailChallenge, production } from './email-auth.js';

export const accounts = Router();
const limit = rateLimit({windowMs:60_000,limit:30,standardHeaders:'draft-8',legacyHeaders:false,
  message:{error:'too_many_requests'}});
export function credentials(body) {
  const email = text(body?.email,254).toLowerCase();
  const password = body?.password;
  requireThat(/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) && typeof password === 'string'
    && password.length >= 12 && password.length <= 128,400,'invalid_credentials');
  return {email,password};
}

accounts.post('/auth/guest', limit, async (_req,res) => {
  const token = await transaction(async c => {
    const id = identifier();
    await c.query("INSERT INTO accounts (id,role) VALUES ($1,'guest')",[id]);
    return session(c,id);
  });
  res.status(201).json({token,role:'guest'});
});

accounts.post('/auth/register', limit, async (req,res) => {
  requireThat(!production(),403,'whatsapp_required');
  const {email,password} = credentials(req.body);
  const hash = await passwordHash(password);
  const id = identifier();
  const token = await transaction(async c => {
    await c.query("INSERT INTO accounts (id,email,password_hash,role) VALUES ($1,$2,$3,'client')",[id,email,hash]);
    return session(c,id);
  });
  res.status(201).json({token,role:'client'});
});

const dummyHash = await passwordHash('invalid-login-placeholder');

accounts.post('/auth/login', limit, async (req,res) => {
  const {email,password} = credentials(req.body);
  const user = await one(db,'SELECT id,email,password_hash,role FROM accounts WHERE email=$1 AND active',[email]);
  const valid = await verifyPassword(password,user?.password_hash ?? dummyHash);
  requireThat(user && valid,401,'invalid_credentials');
  if (production()) {
    requireThat(user.role !== 'client',403,'whatsapp_required');
    return res.status(202).json(await beginEmailChallenge(user));
  }
  res.json({token:await session(db,user.id),role:user.role});
});

accounts.post('/auth/email/verify', limit, async (req,res) => {
  requireThat(production(),404,'not_found');
  res.json(await finishEmailChallenge(req.body?.challengeId,req.body?.code));
});

accounts.post('/auth/logout', auth(), async (req,res) => {
  await db.query('DELETE FROM sessions WHERE token_hash=$1',[req.tokenHash]);
  res.sendStatus(204);
});

accounts.delete('/me', auth('client'), async (req,res) => {
  await transaction(async c => {
    const identity = await one(c,'SELECT phone FROM accounts WHERE id=$1 AND active',[req.user.id]);
    if (identity?.phone) await c.query('SELECT pg_advisory_xact_lock(8,hashtext($1))',[identity.phone]);
    const user = await one(c,'SELECT phone FROM accounts WHERE id=$1 AND active FOR UPDATE',[req.user.id]);
    if (!user) return;
    await c.query('DELETE FROM sessions WHERE account_id=$1',[req.user.id]);
    await c.query('DELETE FROM favorites WHERE account_id=$1',[req.user.id]);
    await c.query('DELETE FROM verified_reviews WHERE account_id=$1',[req.user.id]);
    await c.query("UPDATE guide_entries SET state='deleted',body='[deleted]' WHERE account_id=$1",[req.user.id]);
    await c.query('DELETE FROM guide_reactions WHERE account_id=$1',[req.user.id]);
    await c.query('DELETE FROM brand_follows WHERE account_id=$1',[req.user.id]);
    await c.query('DELETE FROM social_interests WHERE account_id=$1',[req.user.id]);
    await c.query('DELETE FROM post_actions WHERE account_id=$1',[req.user.id]);
    await c.query('DELETE FROM post_comments WHERE account_id=$1',[req.user.id]);
    await c.query('DELETE FROM chat_settings WHERE account_id=$1',[req.user.id]);
    await c.query('DELETE FROM social_chat_members WHERE account_id=$1',[req.user.id]);
    await c.query('DELETE FROM meeting_votes WHERE account_id=$1',[req.user.id]);
    await c.query("UPDATE social_messages SET body='[deleted]',brand_id=NULL,post_id=NULL WHERE account_id=$1",[req.user.id]);
    await c.query('UPDATE social_meetings SET join_code=NULL WHERE organizer=$1',[req.user.id]);
    await c.query('DELETE FROM shop_reviews WHERE account_id=$1',[req.user.id]);
    await c.query(`UPDATE shop_messages SET body='[deleted]' WHERE sender='buyer'
      AND order_id IN (SELECT id FROM shop_orders WHERE account_id=$1)`,[req.user.id]);
    await c.query('UPDATE shop_orders SET phone=NULL WHERE account_id=$1',[req.user.id]);
    await c.query('DELETE FROM entitlements WHERE account_id=$1',[req.user.id]);
    await c.query('DELETE FROM email_challenges WHERE account_id=$1',[req.user.id]);
    if (user.phone) await c.query('DELETE FROM phone_challenges WHERE phone=$1',[user.phone]);
    await c.query("UPDATE support_cases SET message='[deleted]',closed=true WHERE account_id=$1",[req.user.id]);
    await c.query("UPDATE challenges SET status='cancelled',client_id=NULL WHERE client_id=$1 AND status='reserved'",[req.user.id]);
    await c.query('UPDATE challenges SET client_id=NULL WHERE client_id=$1',[req.user.id]);
    await c.query(`UPDATE accounts SET active=false,role='guest',phone=NULL,email=NULL,password_hash=NULL,
      email_verified_at=NULL WHERE id=$1`,[req.user.id]);
  });
  res.sendStatus(204);
});

accounts.get('/me/entitlement', auth(), async (req,res) => {
  const row = await one(db,'SELECT expires_at AS "expiresAt", expires_at>now() AS active FROM entitlements WHERE account_id=$1 AND (NOT $2::boolean OR commercial)',[req.user.id,production()]);
  res.json(row ?? {active:false,expiresAt:null});
});

accounts.get('/me/redemptions', auth('client'), async (req,res) => {
  const {rows} = await db.query(`SELECT id,branch_id,amount,discount,coalesce(applied_basis_points::float/100,applied_percent) AS percent,loyalty_tier AS tier,discount_kind AS "discountKind",calculation_total AS total,status,confirmed_at FROM challenges
    WHERE client_id=$1 AND (NOT $2::boolean OR commercial) AND status IN ('confirmed','reversed') ORDER BY confirmed_at DESC LIMIT 100`,[req.user.id,production()]);
  res.json(rows);
});

accounts.post('/support', auth(), async (req,res) => {
  const row = await one(db,'INSERT INTO support_cases (account_id,message) VALUES ($1,$2) RETURNING id',
    [req.user.id,text(req.body?.message,2000)]);
  res.status(201).json(row);
});
