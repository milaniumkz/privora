import { createHash, createPublicKey, verify } from 'node:crypto';
import { Router } from 'express';
import { rateLimit } from 'express-rate-limit';
import { auth, identifier } from './auth.js';
import { db, transaction } from './db.js';
import { one, requireThat, text } from './http.js';
import { deliverySettings, accessState, advertisingLive } from './ad-settings.js';

const maxActivations = 5;
const seconds = 86400;
const client = auth('client');
const uuid = value => typeof value==='string' && /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(value);
const limiter = rateLimit({windowMs:60000,limit:30,message:{error:'too_many_requests'}});
const lock = (c,id) => c.query('SELECT pg_advisory_xact_lock(10,hashtext($1::text))',[id]);

let signingKeys = new Map(), keysUntil=0, pendingKeys;
async function googleKeys() {
  const result=await fetch('https://www.gstatic.com/admob/reward/verifier-keys.json',
    {signal:AbortSignal.timeout(5000),redirect:'error'});
  if (!result.ok) throw new Error('AdMob public keys unavailable');
  const payload=await result.json();
  signingKeys=new Map(payload.keys.map(row=>[String(row.keyId),createPublicKey(row.pem)]));
  keysUntil=Date.now()+60*60*1000;
}
async function signingKey(id) {
  if (Date.now()>=keysUntil || (!signingKeys.has(id) && Date.now()>keysUntil-59*60*1000)) {
    pendingKeys ??= googleKeys().finally(()=>pendingKeys=undefined);
    await pendingKeys;
  }
  return signingKeys.get(id);
}

async function attestation(action,payload) {
  const url=URL.parse(process.env.MCLUB_DEVICE_VERIFY_URL ?? '');
  const secret=process.env.MCLUB_DEVICE_VERIFY_TOKEN;
  requireThat(url?.protocol==='https:' && secret?.length>=24,503,'device_verification_unavailable');
  const response=await fetch(url,{
    method:'POST',redirect:'error',signal:AbortSignal.timeout(7000),
    headers:{Authorization:'Bearer '+secret,'Content-Type':'application/json'},
    body:JSON.stringify({action,...payload}),
  });
  requireThat(response.ok,503,'device_verification_unavailable');
  return response.json();
}

function unitId(value) {
  return /^ca-app-pub-\d{16}\/(\d{10})$/.exec(value)?.[1] ?? value;
}
const sha = value => createHash('sha256').update(value).digest('hex');

async function progress(c,id) {
  const access=await accessState(c,id);
  const {used}=await one(c,`SELECT count(*)::int AS used FROM reward_attempts WHERE account_id=$1 AND state='activated'`,[id]);
  const attempt=await one(c,`SELECT t.*, (SELECT count(*)::int FROM reward_views v WHERE v.attempt_id=t.id AND v.verified_at IS NOT NULL) AS count
    FROM reward_attempts t WHERE t.account_id=$1 AND
    (t.state='ready' OR t.state='started' AND t.expires_at>now()) LIMIT 1`,[id]);
  return {state:access,attempt,used};
}

async function accountConfirmed(c,id) {
  requireThat(await one(c,"SELECT id FROM accounts WHERE id=$1 AND active AND role='client' AND phone IS NOT NULL",[id]),
    403,'confirmed_account_required');
}

async function cohort(c,id,config) {
  const {eligible}=await one(c,`INSERT INTO reward_cohorts (account_id,eligible) VALUES ($1,$2)
    ON CONFLICT (account_id) DO UPDATE SET eligible=reward_cohorts.eligible RETURNING eligible`,
  [id,parseInt(sha('trial:'+id).slice(0,8),16)%100>=config.holdbackPercent]);
  return eligible;
}

async function activate(c,attempt) {
  await accountConfirmed(c,attempt.account_id);
  const {state,used}=await progress(c,attempt.account_id);
  if (state.adFree || used>=maxActivations) return false;
  const device=await one(c,'SELECT verified_at FROM reward_devices WHERE id=$1 AND account_id=$2',
    [attempt.device_id,attempt.account_id]);
  if (!device || Date.now()-device.verified_at.valueOf()>30*60*1000) return false;
  await c.query(`UPDATE reward_attempts SET state='activated',activated_at=transaction_timestamp(),
    access_until=transaction_timestamp()+make_interval(secs=>reward_seconds) WHERE id=$1 AND state='ready'`,[attempt.id]);
  return true;
}

function callbackInput(original) {
  const raw=original.split('?').slice(1).join('?');
  const match=/^(.+)&signature=([A-Za-z0-9_-]+%3D|[A-Za-z0-9_=-]+)&key_id=(\d+)$/.exec(raw);
  requireThat(match && raw.length<=8192,400,'invalid_ssv_signature');
  const [,canonical,signature,keyId]=match;
  const params=new URLSearchParams(canonical);
  const required=['transaction_id','timestamp','ad_unit','custom_data','user_id','reward_amount','reward_item'];
  requireThat(required.every(key=>params.getAll(key).length===1) && !params.has('signature') && !params.has('key_id'),400,'invalid_ssv_parameters');
  return {canonical,signature:Buffer.from(decodeURIComponent(signature),'base64url'),keyId,params};
}

export function rewardRoutes({resolveKey=signingKey,verifyDevice=attestation,enabled=()=>advertisingLive() &&
  Boolean(process.env.MCLUB_DEVICE_VERIFY_URL && process.env.MCLUB_DEVICE_VERIFY_TOKEN)} = {}) {
  const routes=Router();
  const allowed=config=>enabled() && config.external && config.admob && config.rewarded &&
    ['footer','hero','feed'].some(place=>config[place] &&
      [config.android,config.ios,config.yandexAndroid,config.yandexIos].some(units=>Boolean(units[place])));
  async function serverStatus(c,id,config,platform,assign=false) {
    const ready=allowed(config) && ['android','ios'].includes(platform) && Boolean(config[platform].reward);
    const confirmed=Boolean(await one(c,'SELECT id FROM accounts WHERE id=$1 AND phone IS NOT NULL AND active',[id]));
    const eligible=ready && confirmed && (assign ? await cohort(c,id,config) : (await one(c,
      'SELECT eligible FROM reward_cohorts WHERE account_id=$1',[id]))?.eligible===true);
    const {state,attempt,used}=await progress(c,id);
    return {available:eligible,threshold:attempt?.threshold ?? config.viewsRequired,
      remaining:Math.max(0,maxActivations-used),max:maxActivations,rewardHours:24,
      benefits:['24 часа без внешних объявлений'],trialUntil:state.trialUntil,member:state.member,
      attempt:attempt ? {id:attempt.id,state:attempt.state,views:attempt.count,threshold:attempt.threshold} : null};
  }

  routes.get('/me/reward',client,async (req,res)=>{
    res.json(await serverStatus(db,req.user.id,await deliverySettings(),req.query.platform,true));
  });
  routes.post('/me/reward/nonce',client,limiter,async (req,res)=>{
    const {platform,installation}=req.body ?? {};
    requireThat(uuid(installation) && ['android','ios'].includes(platform),400,'invalid_device');
    const conf=await deliverySettings();
    const status=await serverStatus(db,req.user.id,conf,platform,true);
    requireThat(status.available && status.remaining>0,403,'reward_unavailable');
    const nonce=identifier();
    await db.query('INSERT INTO reward_nonces (nonce,account_id,installation,platform) VALUES ($1,$2,$3,$4)',
      [nonce,req.user.id,installation,platform]);
    res.json({nonce,...(platform==='android' && /^\d{5,20}$/.test(process.env.MCLUB_PLAY_PROJECT_NUMBER ?? '')
      ? {projectNumber:process.env.MCLUB_PLAY_PROJECT_NUMBER} : {})});
  });
  routes.post('/me/reward/attest',client,limiter,async (req,res)=>{
    const {nonce,proof}=req.body ?? {};
    requireThat(uuid(nonce) && proof && typeof proof==='object' && !Array.isArray(proof),400,'invalid_device');
    const row=await one(db,`UPDATE reward_nonces SET used=true WHERE nonce=$1 AND account_id=$2 AND NOT used
      AND expires_at>now() RETURNING *`,[nonce,req.user.id]);
    requireThat(row,403,'device_nonce_expired');
    const conf=await deliverySettings();
    requireThat(allowed(conf) && conf[row.platform].reward,403,'reward_unavailable');
    const result=await verifyDevice('verify',{nonce,account:req.user.id,installation:row.installation,platform:row.platform,proof});
    requireThat(result?.verified===true && typeof result.binding==='string' && result.binding.length>=16 &&
      result.binding.length<=256 && ['clean','used'].includes(result.state),403,'device_review_required');
    const id=sha(row.platform+':'+result.binding);
    const resultId=await transaction(async c=>{
      await accountConfirmed(c,req.user.id);
      await lock(c,req.user.id);
      await c.query('SELECT pg_advisory_xact_lock(11,hashtext($1::text))',[id]);
      const known=await one(c,'SELECT account_id FROM reward_devices WHERE id=$1',[id]);
      if (known) {
        requireThat(known.account_id===req.user.id,403,'device_other_account');
        requireThat(result.state==='used',403,'device_review_required');
      } else {
        requireThat(result.state==='clean' && typeof result.markToken==='string' && result.markToken.length>=16,403,'device_review_required');
        const marked=await verifyDevice('mark',{platform:row.platform,markToken:result.markToken,account:req.user.id});
        requireThat(marked?.marked===true,403,'device_review_required');
      }
      await c.query(`INSERT INTO reward_devices (id,platform,account_id) VALUES ($1,$2,$3)
        ON CONFLICT (id) DO UPDATE SET verified_at=clock_timestamp()`,[id,row.platform,req.user.id]);
      return id;
    });
    res.json({device:resultId});
  });
  routes.post('/me/reward/attempt',client,limiter,async (req,res)=>{
    const id=text(req.body?.device,64);
    const result=await transaction(async c=>{
      await lock(c,req.user.id);
      await accountConfirmed(c,req.user.id);
      const device=await one(c,`SELECT * FROM reward_devices WHERE id=$1 AND account_id=$2
        AND verified_at>now()-interval '30 minutes'`,[id,req.user.id]);
      requireThat(device,403,'device_verification_required');
      const conf=await deliverySettings(c);
      const adUnit=conf[device.platform].reward;
      requireThat(allowed(conf) && adUnit && await cohort(c,req.user.id,conf),403,'reward_unavailable');
      const {used,state,attempt}=await progress(c,req.user.id);
      requireThat(used<maxActivations && !state.adFree,409,'reward_unavailable');
      await c.query("UPDATE reward_attempts SET state='expired' WHERE account_id=$1 AND state='started' AND expires_at<=now()",[req.user.id]);
      if (attempt) {
        if (attempt.device_id!==id) {
          await c.query('UPDATE reward_attempts SET device_id=$2 WHERE id=$1',[attempt.id,id]);
        }
        if (attempt.state==='ready') {
          await activate(c,{...attempt,device_id:id});
          return {id:attempt.id,threshold:attempt.threshold,ready:true};
        }
        return {id:attempt.id,threshold:attempt.threshold};
      }
      return one(c,`INSERT INTO reward_attempts (id,account_id,device_id,ad_unit,threshold,reward_seconds)
        VALUES ($1,$2,$3,$4,$5,$6) RETURNING id,threshold`,[identifier(),req.user.id,id,adUnit,conf.viewsRequired,seconds]);
    });
    res.json(result);
  });
  routes.post('/me/reward/attempt/:id/view',client,limiter,async (req,res)=>{
    const result=await transaction(async c=>{
      await lock(c,req.user.id);
      await accountConfirmed(c,req.user.id);
      requireThat(allowed(await deliverySettings(c)),403,'reward_unavailable');
      const {state,attempt,used}=await progress(c,req.user.id);
      requireThat(!state.adFree && used<maxActivations && attempt?.state==='started' && attempt.id===req.params.id,409,'reward_unavailable');
      const device=await one(c,`SELECT 1 FROM reward_devices WHERE id=$1 AND account_id=$2 AND verified_at>now()-interval '30 minutes'`,
        [attempt.device_id,req.user.id]);
      requireThat(device,403,'device_verification_required');
      requireThat(!await one(c,`SELECT 1 FROM reward_views WHERE attempt_id=$1 AND verified_at IS NULL
        AND requested_at>now()-interval '1 minute'`,[attempt.id]),409,'reward_view_pending');
      const view=identifier();
      await c.query('INSERT INTO reward_views (id,attempt_id) VALUES ($1,$2)',[view,attempt.id]);
      return {adUnit:attempt.ad_unit,userId:req.user.id,customData:attempt.id+':'+view};
    });
    res.json(result);
  });
  routes.post('/me/reward/attempt/:id/abandon-view',client,limiter,async (req,res)=>{
    const view=req.body?.viewId;
    requireThat(uuid(view),400,'invalid_input');
    await db.query(`UPDATE reward_views v SET requested_at=now()-interval '2 minutes'
      FROM reward_attempts a WHERE v.id=$1 AND v.attempt_id=a.id AND a.id::text=$2 AND a.account_id=$3
      AND v.verified_at IS NULL`,[view,req.params.id,req.user.id]);
    res.sendStatus(204);
  });

  routes.get('/ads/admob/ssv',async (req,res)=>{
    const {canonical,signature,keyId,params}=callbackInput(req.originalUrl);
    const key=await resolveKey(keyId);
    requireThat(key && verify('sha256',Buffer.from(canonical),key,signature),403,'invalid_ssv_signature');
    const account=params.get('user_id');
    const [attemptId,viewId,extra]=params.get('custom_data').split(':');
    const event=params.get('transaction_id');
    const at=Number(params.get('timestamp'));
    requireThat(uuid(account) && uuid(attemptId) && uuid(viewId) && !extra && /^[\w-]{1,128}$/.test(event)
      && Number.isSafeInteger(at) && at<=Date.now()+5*60000 && at>=Date.now()-3*86400000,400,'invalid_ssv_parameters');
    await transaction(async c=>{
      await lock(c,account);
      const attempt=await one(c,'SELECT * FROM reward_attempts WHERE id=$1 AND account_id=$2 FOR UPDATE',[attemptId,account]);
      requireThat(attempt && unitId(params.get('ad_unit'))===unitId(attempt.ad_unit)
        && params.get('reward_amount')==='1' && params.get('reward_item')==='mclub_view',403,'invalid_ssv_target');
      if (attempt.state!=='started' || attempt.expires_at.getTime()<at || attempt.created_at.getTime()>at+60000) return;
      const view=await one(c,`UPDATE reward_views SET verified_at=clock_timestamp(),transaction_id=$3
        WHERE id=$1 AND attempt_id=$2 AND verified_at IS NULL AND
        NOT EXISTS (SELECT 1 FROM reward_views WHERE transaction_id=$3) RETURNING id`,[viewId,attemptId,event]);
      if (!view) return;
      const {count}=await one(c,'SELECT count(*)::int AS count FROM reward_views WHERE attempt_id=$1 AND verified_at IS NOT NULL',[attemptId]);
      if (count!==attempt.threshold) return;
      await c.query("UPDATE reward_attempts SET state='ready' WHERE id=$1",[attemptId]);
      await activate(c,attempt);
    });
    res.sendStatus(200);
  });
  return routes;
}
