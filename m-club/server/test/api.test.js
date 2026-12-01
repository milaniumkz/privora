import assert from 'node:assert/strict';
import { createHmac, randomUUID } from 'node:crypto';
import { once } from 'node:events';
import { readFile } from 'node:fs/promises';
import { after, before, test } from 'node:test';
import { identifier, passwordHash } from '../src/auth.js';
import { db, transaction } from '../src/db.js';
import { app } from '../src/server.js';
import jsQR from 'jsqr';
import { PNG } from 'pngjs';

let server, base, admin;
const unique = randomUUID();
const password = 'integration-only-password';
const email = role => `${role}-${unique}@example.test`;

async function api(path, {method = 'GET',token,body,status = 200} = {}) {
  const result = await fetch(base + '/v1' + path,{
    method,
    headers:{...(token && {Authorization:'Bearer ' + token}),...(body && {'Content-Type':'application/json'})},
    body:body && JSON.stringify(body),
  });
  const data = result.status === 204 ? null : await result.json();
  assert.equal(result.status,status,JSON.stringify(data));
  return data;
}

async function login(role) {
  return (await api('/auth/login',{method:'POST',body:{email:email(role),password}})).token;
}

before(async () => {
  if (process.env.MCLUB_TEST_DATABASE !== '1') throw new Error('Use a separate test database and set MCLUB_TEST_DATABASE=1');
  process.env.MCLUB_DEMO_REDEMPTIONS = '1';
  for (const file of ['schema','demo']) {
    const sql = await readFile(new URL(`../sql/${file}.sql`,import.meta.url),'utf8');
    await transaction(c => c.query(sql));
  }
  await db.query("INSERT INTO accounts (id,email,password_hash,role) VALUES ($1,$2,$3,'admin')",
    [identifier(),email('admin'),await passwordHash(password)]);
  server = app.listen(0,'127.0.0.1');
  await once(server,'listening');
  base = 'http://127.0.0.1:' + server.address().port;
  admin = await login('admin');
});

after(async () => {
  if (server) await new Promise(resolve => server.close(resolve));
  await db.end();
});

test('public catalog, bounds and isolated guest favorites', async () => {
  const cities = await api('/cities');
  assert(cities.some(city => city.id === 'almaty'));
  const offers = await api('/offers?city=almaty&category=beauty&bbox=0,0,1,1');
  assert(offers.some(offer => offer.id === 'line'));
  assert(offers.every(offer => offer.category === 'beauty'));
  assert.deepEqual(await api('/offers?city=astana'),[]);
  assert.equal((await api('/offers/forma')).address,'ул. Байтурсынова, 78');
  const first = (await api('/auth/guest',{method:'POST',status:201})).token;
  const second = (await api('/auth/guest',{method:'POST',status:201})).token;
  await api('/me/favorites/forma',{method:'PUT',token:first,status:204});
  await api('/me/favorites/forma',{method:'PUT',token:first,status:204});
  assert.deepEqual((await api('/me/favorites',{token:first})).map(row => row.id),['forma']);
  assert.deepEqual(await api('/me/favorites',{token:second}),[]);
  await api('/me/favorites/forma',{method:'DELETE',token:first,status:204});
});

test('branch scopes, offer moderation, test checkout, reports and reversal', async () => {
  async function staff(branch,role,loginAs,token) {
    return api(`/partner/branches/${branch}/staff`,{method:'POST',token,
      body:{email:email(loginAs),password,role,reason:'Integration test'},status:201});
  }
  const ref = unique.slice(0,8);
  const partnerId = 'partner-' + ref;
  const branchId = 'branch-' + ref;
  const offerId = 'offer-' + ref;
  await api('/admin/partners',{method:'POST',token:admin,body:{id:partnerId,name:'Integration partner'},status:201});
  await api('/admin/branches',{method:'POST',token:admin,status:201,body:{
    id:branchId,organizationId:partnerId,cityId:'almaty',name:'Integration place',address:'Test address',
    hours:'9–18',phone:'Test phone',x:.5,y:.5,
  }});

  await staff(branchId,'owner','owner',admin);
  const owner = await login('owner');
  const cashierAccount = await staff(branchId,'cashier','cashier',owner);
  const cashier = await login('cashier');
  assert.deepEqual((await api('/partner/branches',{token:cashier})).map(x=>x.id),[branchId]);
  await api('/partner/branches/line-bostandyk/offers',{token:cashier,status:404});

  const offer = await api(`/partner/branches/${branchId}/offers/${offerId}/versions`,{method:'POST',token:owner,status:201,
    body:{category:'beauty',description:'Test offer',terms:'Test terms',restrictions:'Test restrictions',
      image:'spa.jpg',percent:15,minimum:5000,maximumDiscount:1500,
      startsAt:'2020-01-01T00:00:00Z',endsAt:'2099-01-01T00:00:00Z',totalLimit:2,clientLimit:1}});
  await api('/offers/' + offerId,{status:404});
  await api(`/partner/offer-versions/${offer.id}/submit`,{method:'POST',token:owner,status:204});
  await api(`/admin/offer-versions/${offer.id}/moderate`,{method:'POST',token:owner,body:{status:'published',reason:'Test'},status:403});
  await api(`/admin/offer-versions/${offer.id}/moderate`,{method:'POST',token:admin,body:{status:'published',reason:'Test'},status:204});
  const published = await api('/offers/' + offerId);
  assert.equal(published.percent,15);
  assert.equal(published.maximumDiscount,1500);
  const futureOfferId = offerId + '-future';
  const futureOffer = await api(`/partner/branches/${branchId}/offers/${futureOfferId}/versions`,{
    method:'POST',token:owner,status:201,body:{
      category:'beauty',description:'Future offer',terms:'Test',restrictions:'Test',
      image:'spa.jpg',percent:15,minimum:0,startsAt:'2099-01-01T00:00:00Z',
    }});
  await api(`/partner/offer-versions/${futureOffer.id}/submit`,{method:'POST',token:owner,status:204});
  await api(`/admin/offer-versions/${futureOffer.id}/moderate`,{
    method:'POST',token:admin,body:{status:'published',reason:'Test'},status:204});
  await api('/offers/' + futureOfferId,{status:404});
  await api(`/partner/branches/${branchId}/demo-challenges`,{
    method:'POST',token:cashier,body:{offerId:futureOfferId,receipt:unique + '-future',amount:12000},status:404});


  const client = (await api('/auth/register',{method:'POST',body:{email:email('client'),password},status:201})).token;
  const {id:clientId} = await api('/me',{token:client});
  const campaign = await api(`/partner/branches/${branchId}/campaigns`,{
    method:'POST',token:owner,body:{title:'Campaign for test'},status:201});
  await api(`/admin/campaigns/${campaign.id}`,{method:'PATCH',token:admin,
    body:{status:'active',reason:'Test'},status:409});
  await api(`/admin/campaigns/${campaign.id}`,{method:'PATCH',token:admin,
    body:{status:'approved',reason:'Test'},status:204});
  assert.equal((await api(`/partner/branches/${branchId}/campaigns`,{token:owner}))[0].status,'approved');

  const ticket = await api('/support',{method:'POST',token:client,body:{message:'Integration test'},status:201});
  await api(`/admin/support/${ticket.id}/close`,{method:'PATCH',token:admin,status:204});

  const challenge = await api(`/partner/branches/${branchId}/demo-challenges`,{
    method:'POST',token:cashier,body:{offerId,receipt:unique,amount:12000},status:201});
  await api('/redemptions/demo/reserve',{method:'POST',token:client,body:{code:challenge.code},status:403});
  await api(`/admin/demo-entitlements/${clientId}`,{method:'PUT',token:admin,body:{days:2,reason:'Test'},status:204});
  const preview = await api('/redemptions/demo/preview',{method:'POST',token:client,body:{code:challenge.code}});
  assert.equal(preview.discount,1500);
  assert.equal(preview.total,10500);
  await api('/redemptions/demo/reserve',{method:'POST',token:client,body:{code:challenge.code}});
  assert.deepEqual(await api('/me/redemptions',{token:client}),[]);
  const confirm = () => api(`/partner/demo-challenges/${challenge.id}/confirm`,{method:'POST',token:cashier});
  assert.deepEqual(await Promise.all([confirm(),confirm()]),[
    {...preview,status:'confirmed'},{...preview,status:'confirmed'},
  ]);
  assert.equal((await api(`/partner/branches/${branchId}/reports`,{token:owner})).confirmed,1);
  await api(`/partner/demo-challenges/${challenge.id}/reverse`,{method:'POST',token:owner,body:{reason:'Test'}});
  assert.equal((await api(`/partner/branches/${branchId}/reports`,{token:owner})).reversed,1);
  const csv = await fetch(base + `/v1/partner/branches/${branchId}/reports?format=csv`,
    {headers:{Authorization:'Bearer ' + owner}});
  assert.equal(csv.status,200);
  assert.equal(await csv.text(),'confirmed,reversed,savings\n0,1,0\n');

  const unfinished = await api(`/partner/branches/${branchId}/demo-challenges`,{
    method:'POST',token:cashier,body:{offerId,receipt:unique + '-2',amount:12000},status:201});
  const limitError = await api('/redemptions/demo/reserve',{method:'POST',token:client,body:{code:unfinished.code},status:409});
  assert.equal(limitError.error,'client_limit_reached');
  process.env.MCLUB_REAL_REDEMPTIONS = '1';
  try {
    const issue = () => api(`/partner/branches/${branchId}/qr-challenges`,{
      method:'POST',token:cashier,body:{offerId,receipt:unique + '-live',amount:12000},status:201});
    const [real,retry] = await Promise.all([issue(),issue()]);
    assert.deepEqual(retry,real);
    assert.match(real.qrImage,/^data:image\/png;base64,iVBORw0KGgo/);
    const png = PNG.sync.read(Buffer.from(real.qrImage.split(',')[1],'base64'));
    assert.equal(jsQR(new Uint8ClampedArray(png.data),png.width,png.height)?.data,'mclub:v1:' + real.code);
    await api('/redemptions/demo/preview',{method:'POST',token:client,body:{code:real.code},status:404});
    await api('/redemptions/preview',{method:'POST',token:client,body:{code:real.code},status:403});
    const member = (await api('/auth/register',{method:'POST',body:{email:email('member'),password},status:201})).token;
    const {id:memberId} = await api('/me',{token:member});
    await db.query("INSERT INTO entitlements (account_id,expires_at,commercial) VALUES ($1,now()+interval '1 day',true)",[memberId]);
    await api('/redemptions/reserve',{method:'POST',token:member,body:{code:real.code}});
    const confirmed = await api(`/partner/qr-challenges/${real.id}/confirm`,{method:'POST',token:cashier});
    assert.equal(confirmed.status,'confirmed');
    assert.equal(confirmed.discount,1500);
    const overCapacity = await api(`/partner/branches/${branchId}/qr-challenges`,{
      method:'POST',token:cashier,body:{offerId,receipt:unique + '-over',amount:12000},status:201});
    const full = await api('/redemptions/reserve',{method:'POST',token:member,body:{code:overCapacity.code},status:409});
    assert.equal(full.error,'offer_limit_reached');
  } finally {
    delete process.env.MCLUB_REAL_REDEMPTIONS;
  }

  await api(`/admin/partners/${partnerId}`,{method:'PATCH',token:admin,
    body:{active:false,reason:'Test'},status:204});
  await api('/offers/' + offerId,{status:404});
  await api('/redemptions/demo/reserve',{method:'POST',token:client,body:{code:unfinished.code},status:409});

  await api(`/partner/branches/${branchId}/staff/${cashierAccount.id}`,{method:'DELETE',token:owner,
    body:{reason:'Test'},status:204});
  assert.deepEqual(await api('/partner/branches',{token:cashier}),[]);
});

test('commercial authentication requires email assurance and rejects OTP replay', async () => {
  const previous = process.env.NODE_ENV;
  const {id} = await api('/me',{token:admin});
  const code = '00426001';
  process.env.NODE_ENV = 'production';
  process.env.MCLUB_EMAIL_CODE_KEY = 'integration-test-only-email-test-key';
  async function fixture() {
    const challengeId = randomUUID();
    const hash = createHmac('sha256',process.env.MCLUB_EMAIL_CODE_KEY)
      .update(challengeId + ':' + code).digest('hex');
    await db.query('INSERT INTO email_challenges (id,account_id,code_hash) VALUES ($1,$2,$3)',[challengeId,id,hash]);
    return challengeId;
  }
  const verify = (challengeId,value,status) => api('/auth/email/verify',
    {method:'POST',body:{challengeId,code:value},status});
  try {
    await api('/me',{token:admin,status:401});
    const locked = await fixture();
    for (let attempt = 0; attempt < 5; attempt++) await verify(locked,'00000000',401);
    await verify(locked,code,401);
    const fresh = await fixture();
    const results = await Promise.all([verify(fresh,'00000000',401),verify(fresh,code,200)]);
    assert.equal((await api('/me',{token:results[1].token})).role,'admin');
    await verify(fresh,code,401);
  } finally {
    delete process.env.MCLUB_EMAIL_CODE_KEY;
    if (previous === undefined) delete process.env.NODE_ENV;
    else process.env.NODE_ENV = previous;
  }
});

test('admin app settings are versioned, validated and auditable',async () => {
  const cityId = 'city-' + unique.slice(0,8);
  await api('/admin/cities/' + cityId,{method:'PUT',token:admin,body:{name:'City ' + unique,reason:'Test city'}});
  assert((await api('/cities')).some(city => city.id === cityId));
  await api('/admin/cities/' + cityId,{method:'PUT',token:admin,body:{name:'City renamed ' + unique,reason:'Test rename'}});
  assert.equal((await api('/cities')).find(city => city.id === cityId).name,'City renamed ' + unique);
  const initial = await api('/app-config');
  const guest = (await api('/auth/guest',{method:'POST',status:201})).token;
  const request = (token,revision,patch,status) => api('/admin/app-config',{
    method:'PATCH',token,body:{revision,patch,reason:'Integration test'},status});
  await request(guest,initial.revision,{homeTitle:'Unauthorized'},403);
  await request(admin,initial.revision,{unsafeScript:'no'},400);
  const changed = await request(admin,initial.revision,{
    homeTitle:'Новая главная',defaultCityId:'astana',featuredOfferId:'forma',
    announcement:'Плановые работы',checkoutEnabled:false,
  },200);
  assert(changed.revision > initial.revision);
  assert.equal((await api('/app-config')).defaultCityId,'astana');
  assert.equal((await api('/capabilities')).checkoutEnabled,false);
  assert.equal((await request(admin,initial.revision,{homeTitle:'Stale'},409)).error,'settings_changed');
  assert((await api('/admin/audit',{token:admin})).some(row => row.action === 'app_config.changed' && row.target === String(changed.revision)));
  const restored = await api('/admin/app-config/restore',{method:'POST',token:admin,
    body:{revision:changed.revision,target:initial.revision,reason:'Integration test'}});
  assert(restored.revision > changed.revision);
  assert.equal(restored.homeTitle,initial.homeTitle);
  assert.equal(restored.checkoutEnabled,initial.checkoutEnabled);
  assert.equal((await api('/admin/app-config/history',{token:admin}))[0].revision,restored.revision);
});

test('WhatsApp Business sends a code and verifies one client session without exposing its provider token',async (t) => {
  const realFetch = globalThis.fetch;
  const phoneNumberId = '123456789';
  const accessToken = randomUUID();
  const phone = '+7' + String(BigInt('0x' + unique.replaceAll('-','').slice(0,12)) % 10_000_000_000n).padStart(10,'0');
  let sentCode;
  t.mock.method(globalThis,'fetch',async (url,options) => {
    if (!String(url).startsWith('https://graph.facebook.com/')) return realFetch(url,options);
    assert.equal(options.headers.Authorization,'Bearer ' + accessToken);
    if (options.method === 'GET') return Response.json({id:phoneNumberId,display_phone_number:'+7 700 000 00 00'});
    const body = JSON.parse(options.body);
    assert.equal(body.to,phone.slice(1));
    assert.equal(body.template.name,'mclub_login');
    sentCode = body.template.components[0].parameters[0].text;
    assert.match(sentCode,/^[0-9]{8}$/);
    assert.equal(body.template.components[1].parameters[0].text,sentCode);
    return Response.json({messages:[{id:'fixture-message'}]});
  });
  process.env.MCLUB_WHATSAPP_KEY = '11'.repeat(32);
  process.env.MCLUB_PHONE_CODE_KEY = '22'.repeat(32);
  const previousMode = process.env.NODE_ENV;
  try {
    const connect = await api('/admin/whatsapp',{method:'PUT',token:admin,body:{
      phoneNumberId,accessToken,templateName:'mclub_login',language:'ru',reason:'Integration test',
    }});
    assert.equal(connect.connected,true);
    assert(!JSON.stringify(await api('/admin/whatsapp',{token:admin})).includes(accessToken));
    const {rows:[stored]} = await db.query('SELECT token_ciphertext FROM whatsapp_connection');
    assert(!stored.token_ciphertext.includes(accessToken));
    assert.equal((await api('/auth/whatsapp/status')).available,true);
    const start = await api('/auth/whatsapp/start',{method:'POST',body:{phone},status:202});
    assert.deepEqual(Object.keys(start),['challengeId']);
    await api('/auth/whatsapp/start',{method:'POST',body:{phone},status:429});
    process.env.NODE_ENV = 'production';
    const verify = (code,status) => api('/auth/whatsapp/verify',{
      method:'POST',body:{challengeId:start.challengeId,code},status});
    await verify(sentCode === '00000000' ? '10000000' : '00000000',401);
    const client = await verify(sentCode,200);
    assert.equal((await api('/me',{token:client.token})).role,'client');
    await verify(sentCode,401);
    await api('/auth/register',{method:'POST',body:{email:email('blocked'),password},status:403});
    if (previousMode === undefined) delete process.env.NODE_ENV;
    else process.env.NODE_ENV = previousMode;
    await api('/admin/whatsapp',{method:'DELETE',token:admin,body:{reason:'Integration test'},status:204});
    assert.equal((await api('/auth/whatsapp/status')).available,false);
  } finally {
    delete process.env.MCLUB_WHATSAPP_KEY;
    delete process.env.MCLUB_PHONE_CODE_KEY;
    if (previousMode === undefined) delete process.env.NODE_ENV;
    else process.env.NODE_ENV = previousMode;
  }
});
