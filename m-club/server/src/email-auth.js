import { createHmac, randomInt, timingSafeEqual } from 'node:crypto';
import nodemailer from 'nodemailer';
import { identifier, session } from './auth.js';
import { db, transaction } from './db.js';
import { one, requireThat } from './http.js';

export const production = () => process.env.NODE_ENV === 'production';

const smtp = () => ({
  host: process.env.MCLUB_SMTP_HOST,
  port: Number(process.env.MCLUB_SMTP_PORT ?? 587),
  secure: process.env.MCLUB_SMTP_SECURE === '1',
  requireTLS: true,
  auth: {user:process.env.MCLUB_SMTP_USER,pass:process.env.MCLUB_SMTP_PASSWORD},
  connectionTimeout:10_000,
  greetingTimeout:10_000,
  socketTimeout:15_000,
});

export function validateProductionConfig() {
  if (!production()) return;
  const config = smtp();
  const noStaffLogin = process.env.MCLUB_STAFF_LOGIN_DISABLED === '1';
  const smtpInvalid = !config.host || !config.auth.user || !config.auth.pass || !process.env.MCLUB_EMAIL_FROM
    || !Number.isInteger(config.port) || config.port < 1 || config.port > 65535;
  if ((!noStaffLogin && smtpInvalid)
      || (process.env.MCLUB_EMAIL_CODE_KEY?.length ?? 0) < 32
      || (process.env.MCLUB_QR_KEY?.length ?? 0) < 32
      || process.env.MCLUB_QR_KEY === process.env.MCLUB_EMAIL_CODE_KEY) {
    throw new Error('Production requires SMTP settings, an email sender and separate private email-code and QR keys of at least 32 characters');
  }
  if (process.env.MCLUB_DEMO_REDEMPTIONS === '1') throw new Error('Production cannot enable demo redemptions');
}

const codeHash = (id, code) => createHmac('sha256',process.env.MCLUB_EMAIL_CODE_KEY)
  .update(id + ':' + code).digest('hex');

export async function beginEmailChallenge(user) {
  requireThat(process.env.MCLUB_STAFF_LOGIN_DISABLED !== '1',503,'email_delivery_unavailable');
  const id = identifier();
  const code = String(randomInt(0,100_000_000)).padStart(8,'0');
  await transaction(async c => {
    await c.query('SELECT id FROM accounts WHERE id=$1 FOR UPDATE',[user.id]);
    await c.query('DELETE FROM email_challenges WHERE account_id=$1',[user.id]);
    await c.query('INSERT INTO email_challenges (id,account_id,code_hash) VALUES ($1,$2,$3)',[id,user.id,codeHash(id,code)]);
  });
  try {
    await nodemailer.createTransport(smtp()).sendMail({
      from:process.env.MCLUB_EMAIL_FROM,to:user.email,subject:'Код входа M Club',
      text:`Ваш код M Club: ${code}\nКод действует 10 минут. Если вы не запрашивали его, проигнорируйте письмо.`,
    });
  } catch {
    await db.query('DELETE FROM email_challenges WHERE id=$1',[id]);
    requireThat(false,503,'email_delivery_unavailable');
  }
  return {verificationRequired:true,challengeId:id};
}

export async function finishEmailChallenge(id, code) {
  requireThat(process.env.MCLUB_STAFF_LOGIN_DISABLED !== '1',503,'email_delivery_unavailable');
  requireThat(typeof id === 'string' && /^[0-9a-f-]{36}$/.test(id)
    && typeof code === 'string' && /^[0-9]{8}$/.test(code),400,'invalid_email_code');
  const result = await transaction(async c => {
    const match = await one(c,'SELECT account_id FROM email_challenges WHERE id::text=$1',[id]);
    if (!match) return null;
    const user = await one(c,'SELECT id,role FROM accounts WHERE id=$1 AND active FOR UPDATE',[match.account_id]);
    if (!user) return null;
    const row = await one(c,`SELECT code_hash FROM email_challenges
      WHERE id::text=$1 AND account_id=$2 AND expires_at>clock_timestamp() AND attempts<5 FOR UPDATE`,[id,user.id]);
    if (!row) return null;
    if (!timingSafeEqual(Buffer.from(row.code_hash),Buffer.from(codeHash(id,code)))) {
      await c.query('UPDATE email_challenges SET attempts=attempts+1 WHERE id::text=$1',[id]);
      return null;
    }
    await c.query('DELETE FROM email_challenges WHERE id::text=$1',[id]);
    await c.query('UPDATE accounts SET email_verified_at=coalesce(email_verified_at,now()) WHERE id=$1',[user.id]);
    return {token:await session(c,user.id,true),role:user.role};
  });
  requireThat(result,401,'invalid_email_code');
  return result;
}

export async function notifyShopOwners() {
  if (!process.env.MCLUB_SMTP_HOST || process.env.MCLUB_STAFF_LOGIN_DISABLED === '1') return;
  const row = await one(db,`WITH due AS (
    SELECT order_id,account_id FROM shop_order_notifications WHERE next_attempt<=now()
    ORDER BY next_attempt LIMIT 1 FOR UPDATE SKIP LOCKED
  ) UPDATE shop_order_notifications n SET attempts=n.attempts+1,
    next_attempt=now()+interval '5 minutes' FROM due
    WHERE n.order_id=due.order_id AND n.account_id=due.account_id RETURNING n.*`);
  if (!row) return;
  if (row.attempts <= 5) {
    const recipient = await one(db,`SELECT a.email FROM accounts a JOIN memberships m ON m.account_id=a.id
      JOIN shop_orders o ON o.branch_id=m.branch_id WHERE a.id=$1 AND o.id=$2
      AND a.active AND a.role='owner' AND a.email_verified_at IS NOT NULL`,[row.account_id,row.order_id]);
    if (recipient?.email) {
      await nodemailer.createTransport(smtp()).sendMail({
        from:process.env.MCLUB_EMAIL_FROM,to:recipient.email,subject:'Новый заказ в Privora',
        text:'У вашего филиала новый заказ или запрос бронирования. Откройте «Заказы» в приложении Privora Партнёр.',
      });
    }
  }
  await db.query('DELETE FROM shop_order_notifications WHERE order_id=$1 AND account_id=$2',[row.order_id,row.account_id]);
}
