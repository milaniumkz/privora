import { createCipheriv, createDecipheriv, createHmac, randomBytes, randomInt, timingSafeEqual } from 'node:crypto';
import { Router } from 'express';
import { rateLimit } from 'express-rate-limit';
import { auth, identifier, session } from './auth.js';
import { db, transaction } from './db.js';
import { one, requireThat, text } from './http.js';
import { audit } from './management.js';
import { creditRegistration } from './referrals.js';

export const whatsapp = Router();
const limit = rateLimit({windowMs:60_000,limit:30,standardHeaders:'draft-8',legacyHeaders:false,
  message:{error:'too_many_requests'}});
const key = () => {
  const raw = process.env.MCLUB_WHATSAPP_KEY ?? '';
  return /^[0-9a-f]{64}$/i.test(raw) ? Buffer.from(raw,'hex') : null;
};
const otpKey = () => {
  const raw = process.env.MCLUB_PHONE_CODE_KEY ?? '';
  return /^[0-9a-f]{64}$/i.test(raw) ? Buffer.from(raw,'hex') : null;
};
const hash = (id,code) => createHmac('sha256',otpKey()).update(id + ':' + code).digest('hex');
const ready = () => key() !== null && otpKey() !== null
  && process.env.MCLUB_WHATSAPP_KEY !== process.env.MCLUB_PHONE_CODE_KEY;
const graphVersion = () => {
  const value = process.env.MCLUB_META_GRAPH_VERSION ?? 'v23.0';
  requireThat(/^v[0-9]{2}\.0$/.test(value),503,'whatsapp_unavailable');
  return value;
};

function seal(token) {
  const iv = randomBytes(12);
  const cipher = createCipheriv('aes-256-gcm',key(),iv);
  const result = Buffer.concat([cipher.update(token,'utf8'),cipher.final()]);
  return [iv,cipher.getAuthTag(),result].map(value => value.toString('base64url')).join('.');
}

function open(sealed) {
  const [iv,tag,value] = sealed.split('.').map(item => Buffer.from(item,'base64url'));
  const cipher = createDecipheriv('aes-256-gcm',key(),iv);
  cipher.setAuthTag(tag);
  return Buffer.concat([cipher.update(value),cipher.final()]).toString('utf8');
}

async function graph(path,token,body) {
  try {
    const response = await fetch('https://graph.facebook.com/' + graphVersion() + '/' + path,{
      method:body ? 'POST' : 'GET',
      headers:{Authorization:'Bearer ' + token,...(body && {'Content-Type':'application/json'})},
      body:body && JSON.stringify(body),
      signal:AbortSignal.timeout(10_000),
      redirect:'error',
    });
    if (response.ok) return await response.json();
  } catch {
    // Provider diagnostics can contain credential or message details.
  }
  return null;
}

const connection = () => one(db,'SELECT * FROM whatsapp_connection WHERE id=true');
const safe = row => row ? {connected:true,phoneNumberId:row.phone_number_id,displayPhone:row.display_phone,
  templateName:row.template_name,language:row.template_language} : {connected:false};

whatsapp.get('/admin/whatsapp',auth('admin'),async (_req,res) => res.json({...safe(await connection()),available:ready()}));
whatsapp.put('/admin/whatsapp',auth('admin'),async (req,res) => {
  requireThat(ready(),503,'whatsapp_unavailable');
  const body = req.body ?? {};
  const phoneId = text(body.phoneNumberId,32);
  const template = text(body.templateName,80);
  const language = text(body.language,16);
  const token = text(body.accessToken,4096);
  const reason = text(body.reason,300);
  requireThat(/^[0-9]{5,32}$/.test(phoneId) && /^[a-z0-9_]+$/.test(template)
    && /^[a-z]{2,3}(?:_[A-Z]{2})?$/.test(language),400,'invalid_whatsapp_connection');
  const result = await graph(phoneId + '?fields=id,display_phone_number',token);
  requireThat(result?.id === phoneId && typeof result.display_phone_number === 'string',422,'whatsapp_account_unverified');
  const row = await transaction(async c => {
    const saved = await one(c,`INSERT INTO whatsapp_connection (phone_number_id,template_name,template_language,display_phone,token_ciphertext)
      VALUES ($1,$2,$3,$4,$5) ON CONFLICT (id) DO UPDATE SET phone_number_id=EXCLUDED.phone_number_id,
      template_name=EXCLUDED.template_name,template_language=EXCLUDED.template_language,
      display_phone=EXCLUDED.display_phone,token_ciphertext=EXCLUDED.token_ciphertext
      RETURNING phone_number_id,template_name,template_language,display_phone`,
    [phoneId,template,language,result.display_phone_number,seal(token)]);
    await c.query('UPDATE phone_challenges SET consumed=true WHERE NOT consumed');
    await audit(c,req.user,'whatsapp.connected',phoneId,reason);
    return saved;
  });
  res.json(safe(row));
});

whatsapp.delete('/admin/whatsapp',auth('admin'),async (req,res) => {
  const reason = text(req.body?.reason,300);
  await transaction(async c => {
    await c.query('DELETE FROM whatsapp_connection WHERE id=true');
    await c.query('UPDATE phone_challenges SET consumed=true WHERE NOT consumed');
    await audit(c,req.user,'whatsapp.disconnected','whatsapp',reason);
  });
  res.sendStatus(204);
});

whatsapp.get('/auth/whatsapp/status',async (_req,res) => {
  res.json({available:ready() && Boolean(await connection())});
});

whatsapp.post('/auth/whatsapp/start',limit,async (req,res) => {
  const settings = ready() ? await connection() : null;
  requireThat(settings,503,'whatsapp_unavailable');
  const phone = text(req.body?.phone,16);
  requireThat(/^\+[1-9][0-9]{7,14}$/.test(phone),400,'invalid_phone');
  const id = identifier();
  const code = String(randomInt(0,100_000_000)).padStart(8,'0');
  const challenge = await one(db,`INSERT INTO phone_challenges (id,phone,code_hash) VALUES ($1,$2,$3)
    ON CONFLICT (phone) DO UPDATE SET id=EXCLUDED.id,code_hash=EXCLUDED.code_hash,expires_at=EXCLUDED.expires_at,
      sent_at=EXCLUDED.sent_at,attempts=0,consumed=false,send_day=CURRENT_DATE,
      sends_today=CASE WHEN phone_challenges.send_day=CURRENT_DATE THEN phone_challenges.sends_today+1 ELSE 1 END
    WHERE phone_challenges.sent_at<=now()-interval '60 seconds'
      AND (phone_challenges.send_day<>CURRENT_DATE OR phone_challenges.sends_today<10)
    RETURNING id`,[id,phone,hash(id,code)]);
  requireThat(challenge,429,'whatsapp_resend_wait');
  const sent = await graph(settings.phone_number_id + '/messages',open(settings.token_ciphertext),{
    messaging_product:'whatsapp',to:phone.slice(1),type:'template',
    template:{name:settings.template_name,language:{code:settings.template_language},components:[
      {type:'body',parameters:[{type:'text',text:code}]},
      {type:'button',sub_type:'url',index:'0',parameters:[{type:'text',text:code}]},
    ]},
  });
  if (!sent?.messages?.[0]?.id) {
    await db.query('UPDATE phone_challenges SET consumed=true WHERE id=$1',[id]);
    requireThat(false,503,'whatsapp_delivery_unavailable');
  }
  res.status(202).json({challengeId:id});
});

whatsapp.post('/auth/whatsapp/verify',limit,async (req,res) => {
  requireThat(ready() && Boolean(await connection()),503,'whatsapp_unavailable');
  const {challengeId,code,referral} = req.body ?? {};
  requireThat(typeof challengeId === 'string' && /^[0-9a-f-]{36}$/.test(challengeId)
    && typeof code === 'string' && /^[0-9]{8}$/.test(code),400,'invalid_whatsapp_code');
  const result = await transaction(async c => {
    const identity = await one(c,'SELECT phone FROM phone_challenges WHERE id::text=$1',[challengeId]);
    if (!identity) return null;
    await c.query('SELECT pg_advisory_xact_lock(8,hashtext($1))',[identity.phone]);
    const row = await one(c,`SELECT phone,code_hash FROM phone_challenges WHERE id::text=$1
      AND NOT consumed AND expires_at>clock_timestamp() AND attempts<5 FOR UPDATE`,[challengeId]);
    if (!row) return null;
    if (!timingSafeEqual(Buffer.from(row.code_hash),Buffer.from(hash(challengeId,code)))) {
      await c.query('UPDATE phone_challenges SET attempts=attempts+1 WHERE id::text=$1',[challengeId]);
      return null;
    }
    await c.query('UPDATE phone_challenges SET consumed=true WHERE id::text=$1',[challengeId]);
    const created = await one(c,"INSERT INTO accounts (id,phone,role) VALUES ($1,$2,'client') ON CONFLICT (phone) DO NOTHING RETURNING id",
      [identifier(),row.phone]);
    const account = await one(c,"SELECT id FROM accounts WHERE phone=$1 AND role='client' AND active",[row.phone]);
    if (!account) return null;
    await creditRegistration(c,row.phone,account.id,referral,Boolean(created));
    return {token:await session(c,account.id,true),role:'client'};
  });
  requireThat(result,401,'invalid_whatsapp_code');
  res.json(result);
});
