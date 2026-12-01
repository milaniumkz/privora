import { createHash, randomBytes, randomUUID, scrypt, timingSafeEqual } from 'node:crypto';
import { promisify } from 'node:util';
import { db } from './db.js';

const derive = promisify(scrypt);
export const tokenHash = value => createHash('sha256').update(value).digest('hex');
export const identifier = randomUUID;

export async function passwordHash(password, salt = randomBytes(16).toString('hex')) {
  return salt + ':' + (await derive(password, salt, 64)).toString('hex');
}

export async function verifyPassword(password, hash) {
  const actual = await passwordHash(password, hash.split(':')[0]);
  return timingSafeEqual(Buffer.from(actual), Buffer.from(hash));
}

export async function session(connection, id, assured = false) {
  const token = randomBytes(32).toString('base64url');
  await connection.query(`INSERT INTO sessions (token_hash,account_id,email_assured,expires_at)
    SELECT $1,id,$3,now()+CASE WHEN role IN ('owner','cashier','admin') THEN interval '12 hours' ELSE interval '30 days' END
    FROM accounts WHERE id=$2`, [tokenHash(token), id, assured]);
  return token;
}

export function auth(...roles) {
  return async (req, res, next) => {
    const token = /^Bearer ([A-Za-z0-9_-]{43})$/.exec(req.get('authorization') ?? '')?.[1];
    if (!token) return res.status(401).json({error:'authentication_required'});
    const { rows: [user] } = await db.query(
      `SELECT a.id,a.role FROM sessions s JOIN accounts a ON a.id=s.account_id
       WHERE s.token_hash=$1 AND s.expires_at>now() AND a.active
         AND (NOT $2::boolean OR a.role='guest' OR ((a.email_verified_at IS NOT NULL OR a.phone IS NOT NULL) AND s.email_assured))
         AND (NOT $3::boolean OR a.role IN ('client','guest'))`,
       [tokenHash(token),process.env.NODE_ENV === 'production',process.env.MCLUB_STAFF_LOGIN_DISABLED === '1']);
    if (!user) return res.status(401).json({error:'invalid_session'});
    if (roles.length && !roles.includes(user.role)) return res.status(403).json({error:'forbidden'});
    req.user = user;
    req.tokenHash = tokenHash(token);
    next();
  };
}
