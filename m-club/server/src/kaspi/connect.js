import { createCipheriv, createDecipheriv, randomBytes } from 'node:crypto';
import { Router } from 'express';
import { auth, identifier } from '../auth.js';
import { db, transaction } from '../db.js';
import { one, requireThat, text } from '../http.js';
import { audit } from '../management.js';
import protocol from './protocol.cjs';
import crypto from './crypto.cjs';

export const { bankAmount } = protocol;
export const enabled = () => process.env.MCLUB_KASPI_POS_ENABLED === '1';
const key = () => {
  const value = process.env.MCLUB_KASPI_POS_KEY ?? '';
  requireThat(enabled() && /^[a-f0-9]{64}$/i.test(value),503,'kaspi_not_configured');
  return Buffer.from(value,'hex');
};

function encrypt(value) {
  const iv = randomBytes(12);
  const cipher = createCipheriv('aes-256-gcm',key(),iv);
  return [iv,cipher.update(JSON.stringify(value)),cipher.final(),cipher.getAuthTag()]
    .map(value => value.toString('base64url')).join('.');
}

export async function loadKaspi(connection = db) {
  const row = await one(connection,'SELECT state FROM kaspi_connection WHERE singleton');
  if (!row) return {};
  const [iv,value,last,tag] = row.state.split('.').map(part => Buffer.from(part,'base64url'));
  const cipher = createDecipheriv('aes-256-gcm',key(),iv);
  cipher.setAuthTag(tag);
  return JSON.parse(Buffer.concat([cipher.update(value),cipher.update(last),cipher.final()]));
}

async function saveKaspi(connection,state) {
  await connection.query(`INSERT INTO kaspi_connection (state) VALUES ($1)
    ON CONFLICT (singleton) DO UPDATE SET state=EXCLUDED.state`,[encrypt(state)]);
}

export const makeBank = identity => new protocol.KaspiProtocol(identity);
const view = (state,user) => ({
  enabled:enabled(),connected:Boolean(state.session?.tokenSN),
  organization:state.session?.organizationId ? {id:state.session.organizationId,name:state.session.orgName} : null,
  organizations:(state.session?.organizations ?? []).map(item => ({id:item.id,name:item.name})),
  challengeId:state.challenge?.actor === user.id && state.challenge.expires > Date.now() ? state.challenge.id : null,
});

export function connectionRoutes(bank = makeBank) {
  const router = Router();
  const admin = auth('admin');
  router.get('/admin/kaspi',admin,async (req,res) => {
    res.json(view(enabled() ? await loadKaspi() : {},req.user));
  });
  const change = (handler) => async (req,res) => {
    key();
    const result = await transaction(async c => {
      await c.query('SELECT pg_advisory_xact_lock(7,1)');
      const state = await loadKaspi(c);
      const error = await handler(c,state,req);
      await saveKaspi(c,state);
      return {state,error};
    });
    requireThat(!result.error,result.error?.status ?? 502,result.error?.code ?? 'kaspi_unavailable');
    res.json(view(result.state,req.user));
  };
  router.post('/admin/kaspi/start',admin,change(async (_c,state,req) => {
    const phone = protocol.phone10(text(req.body?.phone,24));
    requireThat(/^7\d{9}$/.test(phone),400,'invalid_kaspi_phone');
    requireThat(!state.lastStart || Date.now()-state.lastStart >= 60_000,429,'kaspi_sms_cooldown');
    state.lastStart = Date.now();
    state.identity ??= crypto.createIdentity();
    delete state.challenge;
    const client = bank(state.identity);
    try {
      const attempt = await client.init(phone);
      await client.sendPhone(attempt);
      state.challenge = {...attempt,id:identifier(),actor:req.user.id,expires:Date.now()+300_000,tries:0};
    } catch {
      return {code:'kaspi_sms_unavailable'};
    }
  }));
  router.post('/admin/kaspi/verify',admin,change(async (c,state,req) => {
    const attempt = state.challenge;
    const code = text(req.body?.code,8);
    requireThat(/^\d{4,8}$/.test(code),400,'invalid_kaspi_code');
    requireThat(attempt?.actor === req.user.id && attempt.expires > Date.now() && attempt.tries < 5,409,'kaspi_challenge_expired');
    attempt.tries++;
    let session;
    try {session = await bank(state.identity).verify(attempt,code);} catch {return {code:'kaspi_verification_failed'};}
    if (!session?.tokenSN || !session.secretB64 || !session.organizationId || !session.organizationIin) {
      return {code:'kaspi_verification_failed'};
    }
    const other = await one(c,`SELECT id FROM subscription_payments WHERE organization_id<>$1
      AND state IN ('creating','unknown','pending') LIMIT 1`,[session.organizationId]);
    if (other) return {status:409,code:'kaspi_other_organization_pending'};
    state.session = session;
    delete state.challenge;
    await audit(c,req.user,'kaspi.connected',session.organizationId);
  }));
  router.put('/admin/kaspi/organization',admin,change(async (c,state,req) => {
    const id = text(req.body?.id,32);
    requireThat(state.session?.organizations?.some(item => item.id === id),400,'kaspi_organization_not_available');
    const other = await one(c,`SELECT id FROM subscription_payments WHERE organization_id<>$1
      AND state IN ('creating','unknown','pending') LIMIT 1`,[id]);
    requireThat(!other,409,'kaspi_other_organization_pending');
    try {state.session = await bank(state.identity).selectOrganization(state.session,id);} catch {return {code:'kaspi_unavailable'};}
    await audit(c,req.user,'kaspi.organization',id);
  }));
  router.post('/admin/kaspi/check',admin,async (_req,res) => {
    const state = await loadKaspi();
    requireThat(enabled() && state.session,503,'kaspi_not_connected');
    try {await bank(state.identity).check(state.session);} catch {requireThat(false,502,'kaspi_unavailable');}
    res.json({active:true});
  });
  return router;
}
