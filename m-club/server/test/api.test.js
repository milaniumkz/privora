import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { createHmac, randomUUID, generateKeyPairSync, sign } from 'node:crypto';
import { once } from 'node:events';
import { readFile } from 'node:fs/promises';
import { after, before, test } from 'node:test';
import { identifier, passwordHash, session } from '../src/auth.js';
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
  process.env.MCLUB_ADS_TEST = '1';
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
  const forma = await api('/offers/forma');
  assert.equal(forma.address,'ул. Байтурсынова, 78');
  assert.equal(forma.latitude,43.2426);
  assert.equal(forma.longitude,76.929);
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

  const details = {cityId:'almaty',name:'Integration place',address:'Test address',
    hours:'9–18',phone:'Test phone',x:.5,y:.5,reason:'GPS test'};
  await api('/admin/branches/'+branchId+'/details',{method:'PATCH',token:admin,
    body:{...details,latitude:43.2},status:400});
  const mapped = await api('/admin/branches/'+branchId+'/details',{method:'PATCH',token:admin,
    body:{...details,latitude:43.2,longitude:76.9}});
  assert.equal(mapped.latitude,43.2);
  assert.equal(mapped.longitude,76.9);
  const unchanged = await api('/admin/branches/'+branchId+'/details',{method:'PATCH',token:admin,body:details});
  assert.equal(unchanged.latitude,43.2);
  assert.equal(unchanged.longitude,76.9);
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
    const baseDiscount = await api('/redemptions/preview',{method:'POST',token:client,body:{code:real.code}});
    assert.equal(baseDiscount.discount,120);
    const member = (await api('/auth/register',{method:'POST',body:{email:email('member'),password},status:201})).token;
    const {id:memberId} = await api('/me',{token:member});
    await db.query("INSERT INTO entitlements (account_id,expires_at,commercial) VALUES ($1,now()+interval '1 day',true)",[memberId]);
    await api('/redemptions/reserve',{method:'POST',token:member,body:{code:real.code}});
    const {quoteToken} = await api(`/partner/qr-challenges/${real.id}/quote`,{token:cashier});
    const confirmed = await api(`/partner/qr-challenges/${real.id}/confirm`,{method:'POST',token:cashier,body:{quoteToken}});
    assert.equal(confirmed.status,'confirmed');
    assert.equal(confirmed.discount,900);
    const overCapacity = await api(`/partner/branches/${branchId}/qr-challenges`,{
      method:'POST',token:cashier,body:{offerId,receipt:unique + '-over',amount:12000},status:201});
    const renewed = await api('/redemptions/reserve',{method:'POST',token:member,body:{code:overCapacity.code}});
    assert.equal(renewed.percent,7.5);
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
    const before = await api('/me',{token:client.token});
    await api('/me/favorites/forma',{method:'PUT',token:client.token,status:204});
    await db.query("UPDATE phone_challenges SET sent_at=now()-interval '65 seconds' WHERE phone=$1",[phone]);
    const retry = await api('/auth/whatsapp/start',{method:'POST',body:{phone},status:202});
    const resumed = await api('/auth/whatsapp/verify',{method:'POST',body:{challengeId:retry.challengeId,code:sentCode}});
    assert.deepEqual(await api('/me',{token:resumed.token}),before);
    assert.equal((await api('/me/favorites',{token:resumed.token})).length,1);
    await api('/me',{method:'DELETE',token:resumed.token,status:204});
    await api('/me',{token:client.token,status:401});
    await api('/me',{token:resumed.token,status:401});
    const created = await api('/auth/whatsapp/start',{method:'POST',body:{phone},status:202});
    const fresh = await api('/auth/whatsapp/verify',{method:'POST',body:{challengeId:created.challengeId,code:sentCode}});
    assert.notEqual((await api('/me',{token:fresh.token})).id,before.id);
    assert.deepEqual(await api('/me/favorites',{token:fresh.token}),[]);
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

test('Kaspi cashier joins, a single link opens, and only a bound bank operation extends membership',async () => {
  const express = (await import('express')).default;
  const {connectionRoutes} = await import('../src/kaspi/connect.js');
  const {subscriptionRoutes,pollKaspi} = await import('../src/kaspi/subscriptions.js');
  const cashier = {tokenSN:'fixture-bank-token',secretB64:'fixture-bank-secret',
    organizationId:'9981',organizationIin:'456789000000',orgName:'Fixture organization',
    organizations:[{id:'9981',name:'Fixture organization'}]};
  const bankId = String(BigInt('0x' + unique.replaceAll('-','').slice(0,12)) + 100000n);
  let calls = 0;
  let operationId = bankId;
  let ambiguous = false;
  let amount = 0;
  let detailsAmount = 2;
  let providerStatus = 'Wait';
  const bank = () => ({
    init:async () => ({processId:'fixture-process'}),
    sendPhone:async () => {},
    verify:async (_attempt,code) => {assert.equal(code,'123456'); return cashier;},
    check:async () => true,
    createPaymentLink:async (_session,order) => {
      calls++;
      amount = order.amount;
      if (ambiguous) throw new Error('fixture timeout');
      await new Promise(resolve=>setTimeout(resolve,20));
      return {operationId,paymentUrl:'https://pay.kaspi.kz/pay/fixture-test'};
    },
    testLinkStatus:async () => ({Status:providerStatus,QrOperationId:operationId,Amount:amount}),
    qrOperationDetails:async () => ({QrOperationId:operationId,OrganizationIdn:cashier.organizationIin,Amount:detailsAmount}),
  });
  const previousBase = base;
  const fixture = express();
  fixture.use(express.json());
  fixture.use('/v1',connectionRoutes(bank),subscriptionRoutes(bank));
  fixture.use((error,_req,res,_next) => res.status(error.status ?? 500).json({error:error.message}));
  const service = fixture.listen(0,'127.0.0.1');
  await once(service,'listening');
  process.env.MCLUB_KASPI_POS_ENABLED = '1';
  process.env.MCLUB_KASPI_POS_KEY = '33'.repeat(32);
  let connection;
  try {
    const member = (await api('/auth/register',{method:'POST',body:{email:email('kaspi-member'),password},status:201})).token;
    const {id} = await api('/me',{token:member});
    base = 'http://127.0.0.1:' + service.address().port;
    await db.query('DELETE FROM kaspi_connection');
    await api('/admin/kaspi/start',{method:'POST',token:member,body:{phone:'+77000000000'},status:403});
    const challenge = await api('/admin/kaspi/start',{method:'POST',token:admin,body:{phone:'+77000000000'}});
    assert(challenge.challengeId);
    connection = await api('/admin/kaspi/verify',{method:'POST',token:admin,body:{code:'123456'}});
    assert.equal(connection.organization.id,cashier.organizationId);
    assert(!JSON.stringify(connection).includes(cashier.tokenSN));
    assert.equal((await api('/admin/kaspi/check',{method:'POST',token:admin})).active,true);
    for (const [months,value] of [[1,1],[6,2],[12,3]]) {
      await api('/admin/subscription/plans/'+months,{method:'PUT',token:admin,
        body:{amount:value,active:true,reason:'Fixture price'}});
    }
    assert.deepEqual((await api('/subscription/plans')).plans,[{months:1,amount:1},{months:6,amount:2},{months:12,amount:3}]);
    const pay = () => api('/me/subscription/payment',{method:'POST',token:member,body:{months:6,amount:10000}});
    const order = await Promise.all([pay(),pay()]);
    assert.equal(order[0].id,order[1].id);
    assert.equal(calls,1);
    assert.equal(amount,2);
    assert.equal((await api('/me/subscription/payment',{token:member})).paymentUrl,'https://pay.kaspi.kz/pay/fixture-test');
    const due = () => db.query('UPDATE subscription_payments SET next_check_at=now() WHERE id=$1',[order[0].id]);
    await pollKaspi(bank);
    assert.equal((await api('/me/subscription/payment',{token:member})).status,'pending');
    providerStatus = 'Processed';
    detailsAmount = 3;
    await due();
    await pollKaspi(bank);
    assert.equal((await db.query('SELECT account_id FROM entitlements WHERE account_id=$1',[id])).rowCount,0);
    detailsAmount = 2;
    await due();
    await Promise.all([pollKaspi(bank),pollKaspi(bank)]);
    assert.equal((await api('/me/subscription/payment',{token:member})).status,'paid');
    const {rows:[right]} = await db.query(`SELECT commercial,expires_at,
      expires_at BETWEEN now()+interval '6 months'-interval '1 minute'
      AND now()+interval '6 months'+interval '1 minute' AS exact_term FROM entitlements WHERE account_id=$1`,[id]);
    assert.equal(right.commercial,true);
    assert.equal(right.exact_term,true);
    await due();
    await pollKaspi(bank);
    assert.deepEqual((await db.query('SELECT expires_at FROM entitlements WHERE account_id=$1',[id])).rows[0].expires_at,right.expires_at);
    base = previousBase;
    assert.equal((await api('/me/entitlement',{token:member})).active,true);
    process.env.MCLUB_REAL_REDEMPTIONS = '1';
    try {
      await api('/partner/branches/forma-center/staff',{method:'POST',token:admin,status:201,
        body:{email:email('kaspi-pilot-cashier'),password,role:'cashier',reason:'Combined flow'}});
      const operator = await login('kaspi-pilot-cashier');
      const ticket = await api('/partner/branches/forma-center/qr-challenges',{method:'POST',token:operator,status:201,
        body:{offerId:'forma',receipt:'kaspi-' + unique,amount:1500}});
      await api('/redemptions/reserve',{method:'POST',token:member,body:{code:ticket.code}});
      const quote = await api('/partner/qr-challenges/' + ticket.id + '/quote',{token:operator});
      const receipt = await api('/partner/qr-challenges/' + ticket.id + '/confirm',
        {method:'POST',token:operator,body:{quoteToken:quote.quoteToken}});
      assert.equal(receipt.discount,112);
      assert.equal((await api('/me/redemptions',{token:member}))[0].status,'confirmed');
    } finally {
      delete process.env.MCLUB_REAL_REDEMPTIONS;
    }
    const campaign = await api('/admin/ad-campaigns',{method:'POST',token:admin,status:201,
      body:{branchId:'forma-center',title:'Pilot banner'}});
    const route = '/admin/ad-campaigns/' + campaign.id;
    await api(route+'/placement',{method:'PATCH',token:admin,body:{offerId:'forma',fee:9,position:1,reason:'Pilot'}});
    const png = PNG.sync.write(new PNG({width:3,height:1}));
    const upload = await fetch(base+'/v1'+route+'/banner',{
      method:'PUT',headers:{Authorization:'Bearer '+admin,'Content-Type':'image/png'},body:png,
    });
    assert.equal(upload.status,204);
    const status = (value,expected) => api('/admin/campaigns/'+campaign.id,{method:'PATCH',token:admin,
      body:{status:value,reason:'Pilot'},status:expected});
    await status('approved',204);
    await status('active',409);
    assert(!(await api('/ads?city=almaty')).some(ad=>ad.id===campaign.id));
    operationId = String(BigInt(bankId)+1n);
    detailsAmount = 9;
    base = 'http://127.0.0.1:' + service.address().port;
    const adOrder = await api('/partner/campaigns/'+campaign.id+'/payment',{method:'POST',token:admin});
    assert.equal(adOrder.amount,9);
    await pollKaspi(bank);
    base = previousBase;
    await status('active',204);
    assert((await api('/ads?city=almaty')).some(ad=>ad.id===campaign.id));
    for (const kind of ['view','view','click','click']) {
      await api('/ads/'+campaign.id+'/events',{method:'POST',token:member,body:{city:'almaty',kind},status:204});
    }
    const operator = await login('kaspi-pilot-cashier');
    process.env.MCLUB_REAL_REDEMPTIONS = '1';
    try {
      const attributed = await api('/partner/branches/forma-center/qr-challenges',{method:'POST',token:operator,status:201,
        body:{offerId:'forma',receipt:'ad-' + unique,amount:1000}});
      await api('/redemptions/reserve',{method:'POST',token:member,body:{code:attributed.code}});
      const quote = await api('/partner/qr-challenges/' + attributed.id + '/quote',{token:operator});
      await api('/partner/qr-challenges/' + attributed.id + '/confirm',
        {method:'POST',token:operator,body:{quoteToken:quote.quoteToken}});
    } finally {
      delete process.env.MCLUB_REAL_REDEMPTIONS;
    }
    const report = await api('/ad-campaigns/'+campaign.id+'/report',{token:admin});
    assert.equal(report.redemptions,1);
    assert.equal(report.savings,'75');
    assert.equal(report.views,1);
    assert.equal(report.clicks,1);
    assert.equal(report.ctr,100);
    assert.equal(report.payment.state,'paid');
    await status('paused',204);
    assert(!(await api('/ads?city=almaty')).some(ad=>ad.id===campaign.id));
    await status('active',204);
    assert((await api('/ads?city=almaty')).some(ad=>ad.id===campaign.id));
    const csv = await fetch(base+'/v1/ad-campaigns/'+campaign.id+'/report?format=csv',{headers:{Authorization:'Bearer '+admin}});
    assert.match(await csv.text(),/date,views,clicks,redemptions,savings\n\d{4}-\d{2}-\d{2},1,1,1,75/);
    assert.equal((await api('/me/entitlement',{token:admin})).active,false);
    const another = (await api('/auth/register',{method:'POST',body:{email:email('kaspi-unknown'),password},status:201})).token;
    base = 'http://127.0.0.1:' + service.address().port;
    ambiguous = true;
    const uncertain = () => api('/me/subscription/payment',{method:'POST',token:another,body:{months:1}});
    const first = await uncertain();
    assert.equal(first.status,'unknown');
    assert.deepEqual(await uncertain(),first);
    assert.equal(calls,3);
  } finally {
    base = previousBase;
    delete process.env.MCLUB_KASPI_POS_ENABLED;
    delete process.env.MCLUB_KASPI_POS_KEY;
    await new Promise(resolve=>service.close(resolve));
  }
});

test('partner shop isolates branches and private orders, and supports invoice chat, QR and reviews', async () => {
  const buyer = (await api('/auth/register',{method:'POST',body:{email:email('shop-buyer'),password},status:201})).token;
  const outsider = (await api('/auth/register',{method:'POST',body:{email:email('shop-outsider'),password},status:201})).token;
  const staff = async (role,branch) => {
    await api('/partner/branches/'+branch+'/staff',{method:'POST',token:admin,status:201,
      body:{role:'owner',email:email(role),password,reason:'shop fixture'}});
    return login(role);
  };
  const owner = await staff('shop-owner','forma-center');
  const otherOwner = await staff('shop-other-owner','line-bostandyk');
  const list = '/partner/branches/forma-center/shop/items';
  const details = {title:'Кофе на вынос',description:'Выдача в филиале',kind:'product',price:1200,active:true};
  await api(list,{method:'POST',token:otherOwner,body:details,status:404});
  const item = await api(list,{method:'POST',token:owner,body:details,status:201});
  assert((await api('/shop/branches/forma-center/items')).some(row=>row.id===item.id));

  const payload = {id:randomUUID(),itemId:item.id,price:1200,bank:'halyk',phone:'+77010000000'};
  const create = body => api('/me/shop/orders',{method:'POST',token:buyer,body,status:201});
  await api('/me/shop/orders',{method:'POST',token:buyer,body:{...payload,price:1},status:409});
  const [order,retry] = await Promise.all([create(payload),create(payload)]);
  assert.deepEqual(order,retry);
  assert.equal(order.status,'requested');
  assert((await api('/partner/shop/orders',{token:owner})).some(row=>row.id===order.id && row.unread));
  assert(!(await api('/partner/shop/orders',{token:otherOwner})).some(row=>row.id===order.id));
  const path = '/shop/orders/'+order.id;
  await api(path+'/messages',{token:outsider,status:404});
  await api(path+'/messages',{token:otherOwner,status:404});
  await api(path+'/messages',{method:'POST',token:buyer,body:{kind:'link',body:'https://example.test'},status:403});
  await api(path+'/messages',{method:'POST',token:owner,body:{kind:'link',body:'javascript:alert(1)'},status:400});
  await api(path+'/messages',{method:'POST',token:buyer,body:{kind:'text',body:'Можно забрать вечером?'},status:204});
  await api(path+'/messages',{method:'POST',token:owner,body:{kind:'link',body:'https://example.test/invoice'},status:204});
  const png = PNG.sync.write(new PNG({width:2,height:2}));
  const upload = await fetch(base+'/v1'+path+'/qr',{method:'POST',
    headers:{Authorization:'Bearer '+owner,'Content-Type':'image/png'},body:png});
  assert.equal(upload.status,204);
  const chat = await api(path+'/messages',{token:buyer});
  assert.equal(chat.order.status,'sent');
  assert.deepEqual(chat.messages.map(message=>message.kind),['text','link','qr']);
  const qrPath = base+'/v1'+path+'/messages/'+chat.messages[2].id+'/qr';
  const photo = await fetch(qrPath,{headers:{Authorization:'Bearer '+buyer}});
  assert.equal(photo.headers.get('content-type'),'image/png');
  assert.deepEqual(Buffer.from(await photo.arrayBuffer()),png);
  assert.equal((await fetch(qrPath,{headers:{Authorization:'Bearer '+outsider}})).status,404);
  await api(path+'/status',{method:'PATCH',token:buyer,body:{status:'paid'},status:409});
  assert.equal((await api(path+'/status',{method:'PATCH',token:owner,body:{status:'paid'}})).status,'paid');
  assert.equal((await api(path+'/status',{method:'PATCH',token:owner,body:{status:'completed'}})).status,'completed');
  await api(list+'/'+item.id,{method:'PUT',token:owner,body:{...details,price:1500,active:false}});
  assert(!(await api('/shop/branches/forma-center/items')).some(row=>row.id===item.id));
  assert.equal((await api(path,{token:buyer})).price,1200);
  await api('/shop/branches/forma-center/review',{method:'PUT',token:buyer,body:{rating:5,body:'Спасибо!'},status:204});
  const [review] = await api('/shop/branches/forma-center/reviews');
  assert.equal(review.rating,5);
  await api('/admin/shop/reviews/'+review.id,{method:'PATCH',token:admin,body:{hidden:true},status:204});
  assert(!(await api('/shop/branches/forma-center/reviews')).some(row=>row.id===review.id));
});

test('bookable services support free appointments and reject simultaneous overlapping confirmations', async () => {
  const buyer = (await api('/auth/register',{method:'POST',body:{email:email('booking-buyer'),password},status:201})).token;
  const list = '/partner/branches/forma-center/shop/items';
  const item = await api(list,{method:'POST',token:admin,status:201,
    body:{title:'Столик',description:'Бронь на час',kind:'service',price:0,active:true,bookingMinutes:60}});
  const bookingAt = new Date(Date.now()+86400000).toISOString();
  const start = () => api('/me/shop/orders',{method:'POST',token:buyer,status:201,
    body:{id:randomUUID(),itemId:item.id,price:0,bookingAt,phone:'+77010000000'}});
  const first = await start();
  const second = await start();
  const confirm = order => fetch(base+'/v1/shop/orders/'+order.id+'/confirm-booking',
    {method:'POST',headers:{Authorization:'Bearer '+admin}});
  const responses = await Promise.all([confirm(first),confirm(second)]);
  assert.deepEqual(responses.map(response=>response.status).sort(),[200,409]);
  const winner = responses[0].ok ? first : second;
  const loser = responses[0].ok ? second : first;
  assert.equal((await api('/shop/orders/'+winner.id,{token:buyer})).status,'confirmed');
  await api('/shop/orders/'+winner.id+'/status',{method:'PATCH',token:buyer,body:{status:'cancelled'}});
  assert.equal((await confirm(loser)).status,200);
  const moved='/shop/orders/'+loser.id+'/reschedule';
  const nextTime=new Date(Date.now()+172800000).toISOString();
  const pending=await api(moved,{method:'PUT',token:buyer,body:{startsAt:nextTime}});
  assert.equal(pending.bookingAt,bookingAt);
  assert.equal(pending.rescheduleAt,nextTime);
  const accepted=await api(moved,{method:'POST',token:admin,body:{approve:true}});
  assert.equal(accepted.bookingAt,nextTime);
  assert.equal(accepted.rescheduleAt,null);
});

test('QR uses base, paid and gifted discounts, refreshes stale quotes and preserves history', async () => {
  const branch = 'forma-center';
  for (const role of ['owner','cashier']) {
    await api('/partner/branches/'+branch+'/staff',{method:'POST',token:admin,status:201,
      body:{email:email('discount-'+role),password,role,reason:'Discount fixture'}});
  }
  const owner = await login('discount-owner');
  const cashier = await login('discount-cashier');
  const create = async suffix => {
    const id = identifier();
    await db.query("INSERT INTO accounts (id,email,password_hash,role) VALUES ($1,$2,$3,'client')",
      [id,email(suffix),await passwordHash(password)]);
    return {id,token:await session(db,id)};
  };
  const free = await create('discount-free');
  const paid = await create('discount-paid');
  const gifted = await create('discount-gifted');
  await db.query("INSERT INTO entitlements (account_id,expires_at,commercial) VALUES ($1,now()+interval '1 day',true)",[paid.id]);
  const giftPath = '/admin/membership-gifts/'+gifted.id;
  const gift = {reference:'gift-'+unique,reason:'Verified gift'};
  const firstGift = await api(giftPath,{method:'PUT',token:admin,body:gift});
  assert.deepEqual(await api(giftPath,{method:'PUT',token:admin,body:gift}),firstGift);
  assert.equal((await api('/admin/discount-policy',{token:admin})).basePercent,1);
  const branchPath = '/partner/branches/'+branch+'/discount';
  await api('/admin/discount-policy',{method:'PUT',token:owner,body:{basePercent:2,reason:'Forbidden'},status:403});
  await api(branchPath,{method:'PUT',token:cashier,body:{clubPercent:15},status:403});
  await api(branchPath,{method:'PUT',token:owner,body:{clubPercent:15}});
  process.env.MCLUB_REAL_REDEMPTIONS='1';
  const start = async account => {
    const issued = await api('/partner/branches/'+branch+'/qr-challenges',{method:'POST',token:cashier,
      body:{receipt:randomUUID(),amount:10000},status:201});
    const preview = await api('/redemptions/preview',{method:'POST',token:account.token,body:{code:issued.code}});
    await api('/redemptions/reserve',{method:'POST',token:account.token,body:{code:issued.code}});
    const path = '/partner/qr-challenges/'+issued.id;
    const quote = await api(path+'/quote',{token:cashier});
    assert.equal(quote.total,preview.total);
    return {path,quote};
  };
  const confirm = (entry,{quoteToken=entry.quote.quoteToken,status=200}={}) =>
    api(entry.path+'/confirm',{method:'POST',token:cashier,body:{quoteToken},status});
  try {
    const original = await start(free);
    assert.equal(original.quote.total,9900);
    assert.deepEqual(await Promise.all([confirm(original),confirm(original)]),
      Array(2).fill({...original.quote,status:'confirmed',quoteToken:undefined}).map(({quoteToken,...rest})=>rest));
    for (const member of [paid,gifted]) {
      const entry = await start(member);
      assert.equal(entry.quote.total,9250);
      assert.equal((await confirm(entry)).percent,7.5);
    }
    await db.query("UPDATE entitlements SET expires_at=now()-interval '1 second' WHERE account_id=$1",[gifted.id]);
    const expired = await start(gifted);
    assert.equal(expired.quote.total,9900);
    const unconfirmed = await start(free);
    await api('/admin/discount-policy',{method:'PUT',token:admin,body:{basePercent:2,reason:'Test policy change'}});
    const stale = await confirm(unconfirmed,{status:409});
    assert.equal(stale.error,'quote_changed');
    assert.equal(stale.quote.total,9800);
    assert.equal((await confirm(unconfirmed,{quoteToken:stale.quote.quoteToken})).total,9800);
    const newReceipt = await start(free);
    assert.equal(newReceipt.quote.total,9800);
    assert.equal((await start(paid)).quote.total,9250);
    const history = await api('/me/redemptions',{token:free.token});
    assert(history.some(row=>row.id===original.quote.id && row.total===9900 && row.percent===1));
    assert(history.some(row=>row.id===unconfirmed.quote.id && row.total===9800 && row.percent===2));
    const [change] = await api('/admin/discount-policy/history',{token:admin});
    assert.equal(change.oldPercent,1);
    assert.equal(change.newPercent,2);
    assert.equal(change.actorId,(await api('/me',{token:admin})).id);
    assert.equal((await api(branchPath,{method:'PUT',token:owner,body:{clubPercent:1}})).warning,true);
    assert.equal((await start(paid)).quote.total,9800);
    assert.equal((await api('/admin/branch-discounts',{token:admin})).find(row=>row.id===branch).warning,true);
    await api(branchPath,{method:'PUT',token:owner,body:{clubPercent:null}});
    assert.equal((await start(paid)).quote.total,9800);
    assert.equal((await api('/offers/forma')).clubPercent,null);
  } finally {
    delete process.env.MCLUB_REAL_REDEMPTIONS;
  }
});

test('brand video, personalization, ad attribution and branch/editor authority',async () => {
  const branch='forma-center',brand='forma';
  const staff = async (name,role,branchId) => {
    const id=identifier();
    await db.query('INSERT INTO accounts (id,email,password_hash,role) VALUES ($1,$2,$3,$4)',[id,email(name),await passwordHash(password),role]);
    if(branchId) await db.query('INSERT INTO memberships VALUES ($1,$2)',[id,branchId]);
    return {id,token:await session(db,id)};
  };
  const owner=await staff('feed-owner','owner',branch);
  const editor=await staff('feed-editor','cashier',branch);
  const outsider=await staff('feed-outsider','cashier','line-bostandyk');
  const viewer=await staff('feed-viewer','client');
  const without=await staff('feed-private','client');
  const root='/partner/brands/'+brand;
  const video=execFileSync('ffmpeg',['-v','error','-f','lavfi','-i','color=green:size=64x64:rate=2',
    '-t','1','-c:v','libx264','-pix_fmt','yuv420p','-movflags','frag_keyframe+empty_moov','-f','mp4','pipe:1']);
  const upload=await fetch(base+'/v1'+root+'/media',{method:'POST',
    headers:{Authorization:'Bearer '+owner.token,'Content-Type':'video/mp4'},body:video});
  assert.equal(upload.status,201,await upload.clone().text());
  const media=await upload.json();
  assert.equal((await fetch(base+'/v1/brand-media/'+media.id)).status,404);
  assert.equal((await fetch(base+'/v1/brand-media/'+media.id+'?preview='+media.preview)).status,200);
  assert.equal((await api('/brands/'+brand)).branches[0].id,branch);
  const draft={body:'Видео кафе',branchId:branch,media:[media.id],state:'draft',pinned:false};
  await api(root+'/posts',{method:'POST',token:outsider.token,body:draft,status:404});
  await api(root+'/staff/'+editor.id,{method:'PUT',token:owner.token,body:{editorial:true,advertising:false},status:204});
  const post=await api(root+'/posts',{method:'POST',token:editor.token,body:draft});
  assert(!(await api('/brands/'+brand+'/posts')).some(row=>row.id===post.id));
  await api(root+'/posts/'+post.id,{method:'PUT',token:editor.token,body:{...draft,state:'published'}});
  const loaded=await fetch(base+'/v1/brand-media/'+media.id,{headers:{Range:'bytes=0-15'}});
  assert.equal(loaded.status,206);
  assert.equal((await loaded.arrayBuffer()).byteLength,16);
  await api('/me/brands/'+brand+'/follow',{method:'PUT',token:viewer.token,body:{following:true},status:204});
  const feed = (actor,mode='city')=>api('/feed',{method:'POST',token:actor.token,body:{city:'almaty',mode}});
  assert((await feed(viewer,'following')).some(row=>row.id===post.id && row.media[0].type==='video/mp4'));
  const service=await api('/partner/branches/'+branch+'/shop/items',{method:'POST',token:owner.token,status:201,
    body:{title:'Бронь столика для теста',description:'Час',active:true,price:0,kind:'service',bookingMinutes:30}});
  const settings={postId:post.id,branchId:branch,cityId:'almaty',objective:'booking',bookingItemId:service.id,
    interests:['coffee'],startsAt:new Date(Date.now()-60000).toISOString(),endsAt:new Date(Date.now()+86400000).toISOString(),
    dailyBudget:1,totalBudget:1};
  await api(root+'/promotions',{method:'POST',token:editor.token,body:settings,status:404});
  const promotion=await api(root+'/promotions',{method:'POST',token:owner.token,body:settings,status:201});
  const path='/partner/promotions/'+promotion.id;
  const adm='/admin/feed-promotions/'+promotion.id;
  const prefs=(actor,personalization,interests)=>api('/me/feed/preferences',{method:'PUT',token:actor.token,
    body:{city:'almaty',personalization,interests},status:204});
  await prefs(viewer,true,['coffee']);
  await prefs(without,false,['coffee']);
  await api('/me/brands/'+brand+'/follow',{method:'PUT',token:without.token,body:{following:true},status:204});
  await api(path+'/state',{method:'PATCH',token:owner.token,body:{state:'active'},status:409});
  await api(path+'/state',{method:'PATCH',token:owner.token,body:{state:'submitted'}});
  await api(adm+'/moderate',{method:'PATCH',token:admin,body:{approved:true,reason:'Проверка'},status:204});
  await api(path+'/state',{method:'PATCH',token:owner.token,body:{state:'active'},status:409});
  await api(adm+'/manual-payment',{method:'POST',token:admin,body:{reference:'test-receipt'},status:204});
  await api(path+'/state',{method:'PATCH',token:owner.token,body:{state:'active'}});
  await api(path+'/state',{method:'PATCH',token:owner.token,body:{state:'paused'}});
  assert(!(await feed(viewer)).some(row=>row.sponsored));
  await api(path+'/state',{method:'PATCH',token:owner.token,body:{state:'active'}});
  assert(!(await feed(without)).some(row=>row.sponsored));
  const ad=(await feed(viewer)).find(row=>row.sponsored);
  assert.equal(ad.id,promotion.id);
  assert.equal(ad.why,'Город и интересы');
  assert(!(await feed(viewer)).some(row=>row.sponsored));
  await api('/feed/ad-views/'+ad.viewId+'/click',{method:'POST',token:viewer.token,status:204});
  await api('/me/brands/'+brand+'/review',{method:'PUT',token:viewer.token,body:{visitId:randomUUID(),kind:'booking',rating:1,body:'Рано'},status:403});
  const booking=await api('/me/shop/orders',{method:'POST',token:viewer.token,status:201,
    body:{id:randomUUID(),itemId:service.id,price:0,phone:'+77010000000',bookingAt:new Date(Date.now()+86400000).toISOString()}});
  await api('/shop/orders/'+booking.id+'/confirm-booking',{method:'POST',token:owner.token});
  const report=()=>api(path+'/report',{token:owner.token});
  assert.equal((await report()).bookings,1);
  assert.equal((await report()).visits,0);
  await api('/shop/orders/'+booking.id+'/status',{method:'PATCH',token:owner.token,body:{status:'completed'},status:409});
  await db.query("UPDATE shop_orders SET booking_at=now()-interval '1 minute' WHERE id=$1",[booking.id]);
  await api('/shop/orders/'+booking.id+'/status',{method:'PATCH',token:owner.token,body:{status:'completed'}});
  assert.deepEqual(await report(),{paidViews:1,clicks:1,spend:1,organicViews:2,bookings:1,visits:1});
  await api('/me/brands/'+brand+'/review',{method:'PUT',token:viewer.token,body:{visitId:booking.id,kind:'booking',rating:1,body:'Честная оценка'},status:204});
  const [review]=await api('/brands/'+brand+'/reviews');
  await api(root+'/reviews/'+review.id+'/reply',{method:'PUT',token:editor.token,body:{body:'Спасибо за отзыв'},status:204});
  await api('/admin/verified-reviews/'+review.id,{method:'PATCH',token:owner.token,body:{hide:true,reason:'Недоступно'},status:403});
  assert.equal((await api('/brands/'+brand+'/reviews'))[0].rating,1);
  const broad=await api(root+'/promotions',{method:'POST',token:owner.token,body:{...settings,interests:[]},status:201});
  await db.query("UPDATE feed_promotions SET state='active',manual_paid_at=now(),starts_at=now()-interval '2 days',ends_at=now()-interval '1 day' WHERE id=$1",[broad.id]);
  assert(!(await feed(without)).some(row=>row.sponsored));
  await db.query("UPDATE feed_promotions SET ends_at=now()+interval '1 day' WHERE id=$1",[broad.id]);
  const local=(await feed(without)).find(row=>row.sponsored);
  assert.equal(local.why,'Город, указанный в приложении');
});

test('actual QR spending unlocks each tier; VIP caps, membership and reversals preserve charge history',async () => {
  const branch='forma-center';
  const {rows:[cashier]}=await db.query("SELECT id FROM accounts WHERE email=$1",[email('discount-cashier')]);
  const {rows:[owner]}=await db.query("SELECT id FROM accounts WHERE email=$1",[email('discount-owner')]);
  const cash=await session(db,cashier.id);
  const own=await session(db,owner.id);
  const buyer=identifier();
  await db.query("INSERT INTO accounts (id,phone,role) VALUES ($1,'+77010000995','client')",[buyer]);
  const token=await session(db,buyer);
  await api('/admin/discount-policy',{method:'PUT',token:admin,body:{basePercent:1,reason:'Loyalty test setup'}});
  await api('/partner/branches/'+branch+'/discount',{method:'PUT',token:own,body:{clubPercent:15}});
  const progress=()=>api('/me/loyalty',{token});
  const price=async amount=>{
    const issued=await api('/partner/branches/'+branch+'/qr-challenges',{method:'POST',token:cash,
      body:{receipt:randomUUID(),amount},status:201});
    return api('/redemptions/reserve',{method:'POST',token,body:{code:issued.code}});
  };
  const pay=quote=>api('/partner/qr-challenges/'+quote.id+'/confirm',{method:'POST',token:cash,body:{quoteToken:quote.quoteToken}});
  process.env.MCLUB_REAL_REDEMPTIONS='1';
  try {
    assert.equal((await progress()).tier.id,'start');
    const first=await price(30000);
    assert.equal(first.percent,1);
    assert.equal((await progress()).spent,0);
    await pay(first);
    assert.equal((await progress()).tier.id,'plus');
    const second=await price(80000);
    assert.equal(second.percent,3);
    await pay(second);
    assert.equal((await progress()).tier.id,'premium');
    const third=await price(160000);
    assert.equal(third.percent,4.5);
    await pay(third);
    assert.equal((await progress()).tier.id,'vip');
    const vip=await price(10000);
    assert.equal(vip.percent,6);
    assert.equal(vip.total,9400);
    await api('/admin/membership-gifts/'+buyer,{method:'PUT',token:admin,body:{reference:'loyalty-'+unique,reason:'Loyalty gift'}});
    const update=await api('/partner/qr-challenges/'+vip.id+'/confirm',{method:'POST',token:cash,
      body:{quoteToken:vip.quoteToken},status:409});
    assert.equal(update.quote.percent,15);
    assert.equal((await pay(update.quote)).total,8500);
    await db.query("UPDATE entitlements SET expires_at=now()-interval '1 second' WHERE account_id=$1",[buyer]);
    assert.equal((await price(10000)).percent,6);
    await api('/partner/qr-challenges/'+third.id+'/reverse',{method:'POST',token:own,body:{reason:'Test reversal'}});
    assert.equal((await progress()).tier.id,'premium');
    const next=await price(10000);
    assert.equal(next.percent,4.5);
    const historical=(await api('/me/redemptions',{token})).find(row=>row.id===vip.id);
    assert.equal(historical.percent,15);
    assert.equal(historical.total,8500);
  }finally{delete process.env.MCLUB_REAL_REDEMPTIONS;}
});

test('referral rewards the tenth verified phone once and rejects self-registration',async () => {
  const {creditRegistration}=await import('../src/referrals.js');
  const inviter=identifier();
  const phone='+77010000880';
  await db.query("INSERT INTO accounts (id,phone,role) VALUES ($1,$2,'client')",[inviter,phone]);
  const token=await session(db,inviter);
  process.env.MCLUB_PHONE_CODE_KEY='ab'.repeat(32);
  try {
    await transaction(c=>creditRegistration(c,phone,inviter,inviter,true));
    const add=async n=>{
      const id=identifier(), phone='+770100008'+String(n).padStart(2,'0');
      await db.query("INSERT INTO accounts (id,phone,role) VALUES ($1,$2,'client')",[id,phone]);
      await transaction(c=>creditRegistration(c,phone,id,inviter,true));
      await transaction(c=>creditRegistration(c,phone,id,inviter,false));
    };
    for(let n=1;n<=9;n++) await add(n);
    assert.deepEqual(await api('/me/referrals',{token}),{code:inviter,credited:9,rewards:0,goal:10});
    await add(10);
    assert.deepEqual(await api('/me/referrals',{token}),{code:inviter,credited:10,rewards:1,goal:10});
    assert.equal((await api('/me/entitlement',{token})).active,true);
  } finally {delete process.env.MCLUB_PHONE_CODE_KEY;}
});

test('a public meeting link exposes no chat, votes can change, revocation stops joins',async () => {
  const person=async (name,n)=>{
    const id=identifier();
    await db.query("INSERT INTO accounts (id,phone,role) VALUES ($1,$2,'client')",[id,'+770100007'+n]);
    const token=await session(db,id);
    const profile=await api('/me/chat-settings',{token});
    return {id,token,profile,name};
  };
  const leader=await person('leader',81), guest=await person('guest',82), stranger=await person('stranger',83);
  const chat=await api('/me/chats',{method:'POST',token:leader.token,status:201,
    body:{title:'Ужин',people:[guest.profile.handle]}});
  const path='/me/chats/'+chat.id;
  await api(path+'/messages',{method:'POST',token:leader.token,body:{body:'личное сообщение'},status:204});
  await api(path+'/messages',{token:stranger.token,status:404});
  assert.equal((await api('/me/chats',{token:guest.token}))[0].unread,1);
  const created=await api(path+'/meetings',{method:'POST',token:leader.token,status:201,body:{
    title:'План на вечер',
    options:[{branchId:'forma-center',startsAt:new Date(Date.now()+86400000).toISOString()},
      {branchId:'line-bostandyk',startsAt:new Date(Date.now()+172800000).toISOString()}],
  }});
  const meet='/me/meetings/'+created.id;
  const data=await api(meet,{token:leader.token});
  const link='/meetings/invite/'+data.joinCode;
  const pub=await api(link);
  assert.equal(pub.title,'План на вечер');
  assert.equal(pub.chat_id,undefined);
  assert.equal(pub.members,undefined);
  await api(meet,{token:stranger.token,status:404});
  for(const option of data.options){
    await api(meet+'/vote',{method:'PUT',token:guest.token,body:{optionId:option.id,rsvp:'going'},status:204});
  }
  await api(meet,{method:'PATCH',token:leader.token,body:{winnerId:data.options[0].id},status:409});
  await api(meet,{method:'PATCH',token:leader.token,body:{winnerId:data.options[1].id},status:204});
  assert.equal((await api(meet,{token:guest.token})).winnerId,data.options[1].id);
  await api(meet+'/vote',{method:'PUT',token:guest.token,body:{optionId:data.options[0].id,rsvp:'maybe'},status:409});
  await api(meet,{method:'PATCH',token:leader.token,body:{revoke:true},status:204});
  await api(link,{status:404});
  await api(link+'/join',{method:'POST',token:stranger.token,status:404});
});

test('weekly guide needs verified visits and unique outside engagement before a single reward',async () => {
  const client=async phone=>{
    const id=identifier();
    await db.query("INSERT INTO accounts (id,phone,role) VALUES ($1,$2,'client')",[id,phone]);
    return {id,token:await session(db,id)};
  };
  const writer=await client('+77010000601');
  const reader=await client('+77010000602');
  const {rows:[cashier]}=await db.query("SELECT id FROM accounts WHERE email=$1",[email('discount-cashier')]);
  const period=await api('/admin/guides',{method:'POST',token:admin,status:201,body:{
    title:'Гид недели',startsAt:new Date(Date.now()-60000).toISOString(),endsAt:new Date(Date.now()+86400000).toISOString(),
    targetPosts:3,minVisits:2,winnersLimit:2,engagement:1,
  }});
  const me='/me/guides/'+period.id;
  const winner='/admin/guides/'+period.id+'/winners/'+writer.id;
  for(const [index,branchId] of ['forma-center','line-bostandyk','drive-medeu'].entries()){
    const visitId=index<2?randomUUID():null;
    if(visitId)await db.query(`INSERT INTO challenges (id,code_hash,branch_id,cashier_id,client_id,receipt,amount,discount,status,confirmed_at,commercial)
      VALUES ($1::uuid,$1::uuid::text,$2,$3,$4,$1::uuid::text,1000,10,'confirmed',now(),true)`,[visitId,branchId,cashier.id,writer.id]);
    const entry=await api(me+'/entries',{method:'POST',token:writer.token,status:201,
      body:{branchId,visitId,kind:visitId?'qr':null,body:'Честная публикация '+index}});
    await api('/admin/guides/entries/'+entry.id,{method:'PATCH',token:admin,body:{approved:true,reason:'Тестовый гид'},status:204});
    const react=(actor,action)=>api('/guides/entries/'+entry.id+'/action',{method:'PUT',token:actor.token,
      body:{action,saved:true},status:204});
    await react(writer,'plan');
    if(index===2){
      await api(winner,{method:'PUT',token:admin,body:{reason:'Попытка без внешнего зачёта'},status:409});
    }
    await react(reader,'save');
    await react(reader,'plan');
  }
  assert.deepEqual((( {posts,visits})=>({posts,visits}))(await api(me,{token:writer.token})),{posts:3,visits:2});
  await api(winner,{method:'PUT',token:admin,body:{reason:'Проверено'},status:204});
  const initial=await api('/me/entitlement',{token:writer.token});
  await api(winner,{method:'PUT',token:admin,body:{reason:'Повтор'},status:204});
  assert.deepEqual(await api('/me/entitlement',{token:writer.token}),initial);
});

test('signed rewarded views honor a frozen threshold, five activations, device ownership and repeated callbacks',async () => {
  const {rewardRoutes}=await import('../src/reward.js');
  const {default: express}=await import('express');
  const keys=generateKeyPairSync('ec',{namedCurve:'prime256v1'});
  const marks=new Set();
  let markerCalls=0;
  const verifyDevice=async (action,payload)=>{
    if(action==='mark'){marks.add(payload.markToken);markerCalls++;return {marked:true};}
    const physical=payload.proof.physical;
    return {verified:true,binding:payload.installation,state:marks.has(physical)?'used':'clean',markToken:physical};
  };
  const fixture=express();
  fixture.use(express.json());
  fixture.use('/v1',rewardRoutes({verifyDevice,resolveKey:async()=>keys.publicKey,enabled:()=>true}));
  fixture.use((error,req,res,next)=>res.status(error.status??500).json({error:error.message}));
  const service=fixture.listen(0,'127.0.0.1');
  await once(service,'listening');
  const bank='ca-app-pub-3940256099942544/5224354917';
  const settings=(patch)=>api('/admin/ad-delivery',{method:'PUT',token:admin,body:{patch,reason:'QA signed callback'}});
  const client=async phone=>{
    const id=identifier();await db.query("INSERT INTO accounts (id,phone,role) VALUES ($1,$2,'client')",[id,phone]);
    return {id,token:await session(db,id)};
  };
  const buyer=await client('+77010000501'), other=await client('+77010000502');
  const install=identifier(), second=identifier();
  const local='http://127.0.0.1:'+service.address().port+'/v1';
  const call=async(path,who,body,status=200)=>{
    const response=await fetch(local+path,{method:body==null?'GET':'POST',headers:{
      Authorization:'Bearer '+who.token,...(body==null?{}:{'Content-Type':'application/json'}),
    },body:body==null?undefined:JSON.stringify(body)});
    const value=await response.json();
    assert.equal(response.status,status,JSON.stringify(value));
    return value;
  };
  const prove=async(who,installation,physical,status=200)=>{
    const {nonce}=await call('/me/reward/nonce',who,{platform:'android',installation});
    return call('/me/reward/attest',who,{nonce,proof:{physical}},status);
  };
  const query=async(view,event=randomUUID(),custom={})=>{
    const params=new URLSearchParams({ad_unit:bank.split('/').at(-1),custom_data:view.customData,
      reward_amount:'1',reward_item:'mclub_view',timestamp:String(Date.now()),transaction_id:event,user_id:view.userId,...custom});
    const canonical=params.toString();
    const signature=sign('sha256',Buffer.from(canonical),keys.privateKey).toString('base64url');
    return local+'/ads/admob/ssv?'+canonical+'&signature='+signature+'&key_id=1';
  };
  const status=()=>call('/me/reward?platform=android',buyer);
  const activate=async(device,threshold)=>{
    const attempt=await call('/me/reward/attempt',buyer,{device});
    assert.equal(attempt.threshold,threshold);
    for(let n=1;n<=threshold;n++){
      const view=await call('/me/reward/attempt/'+attempt.id+'/view',buyer,{});
      const callback=await query(view);
      assert.equal((await fetch(callback)).status,200);
      assert.equal((await fetch(callback)).status,200);
      if(n<threshold) assert.equal((await status()).attempt.views,n);
    }
    const session=await status();
    assert(session.trialUntil);
    const log=await db.query(`SELECT extract(epoch FROM access_until-activated_at)::int AS lifetime
      FROM reward_attempts WHERE id=$1`,[attempt.id]);
    assert.equal(log.rows[0].lifetime,86400);
    await db.query("UPDATE reward_attempts SET access_until=now()-interval '1 second' WHERE id=$1",[attempt.id]);
    return session;
  };
  try{
    await settings({external:true,admob:true,rewarded:true,footer:true,holdbackPercent:0,viewsRequired:3,
      android:{reward:bank,footer:'ca-app-pub-3940256099942544/6300978111'}});
    const physical='marked-fixture-hardware-A';
    const {device}=await prove(buyer,install,physical);
    await prove(other,install,physical,403);
    await prove(other,identifier(),physical,403);
    const attempts=await Promise.all([call('/me/reward/attempt',buyer,{device}),call('/me/reward/attempt',buyer,{device})]);
    assert.deepEqual(attempts[0],attempts[1]);
    const attempt=attempts[0];
    const view=await call('/me/reward/attempt/'+attempt.id+'/view',buyer,{});
    assert.equal((await fetch(await query(view,randomUUID(),{ad_unit:'0000000000'}))).status,403);
    const callback=await query(view);
    for (let batch=0;batch<20;batch++) {
      await Promise.all(Array.from({length:25},async()=>assert.equal((await fetch(callback)).status,200)));
    }
    assert.equal((await status()).attempt.views,1);
    assert.equal((await status()).trialUntil,null);
    await settings({viewsRequired:1});
    assert.equal((await status()).threshold,3);
    for(let n=2;n<=3;n++){
      const next=await call('/me/reward/attempt/'+attempt.id+'/view',buyer,{});
      assert.equal((await fetch(await query(next))).status,200);
      if(n===2)assert.equal((await status()).trialUntil,null);
    }
    assert.equal((await status()).remaining,4);
    await db.query("UPDATE reward_attempts SET access_until=now()-interval '1 second' WHERE id=$1",[attempt.id]);
    const {device:secondDevice}=await prove(buyer,second,'marked-fixture-hardware-B');
    assert.equal(markerCalls,2);
    const deferred=await call('/me/reward/attempt',buyer,{device:secondDevice});
    const watched=await call('/me/reward/attempt/'+deferred.id+'/view',buyer,{});
    await db.query("INSERT INTO entitlements (account_id,expires_at,commercial) VALUES ($1,now()+interval '1 day',true)",[buyer.id]);
    assert.equal((await fetch(await query(watched))).status,200);
    assert.equal((await status()).attempt.state,'ready');
    assert.equal((await status()).remaining,4);
    await db.query("UPDATE entitlements SET expires_at=now()-interval '1 second' WHERE account_id=$1",[buyer.id]);
    assert.equal((await call('/me/reward/attempt',buyer,{device:secondDevice})).ready,true);
    assert.equal((await status()).remaining,3);
    await db.query("UPDATE reward_attempts SET access_until=now()-interval '1 second' WHERE id=$1",[deferred.id]);
    for(let remaining=2;remaining>=0;remaining--){
      assert.equal((await activate(secondDevice,1)).remaining,remaining);
    }
    await call('/me/reward/attempt',buyer,{device:secondDevice},409);
    const report=await api('/admin/ad-outcomes',{token:admin});
    assert(report.cohorts.some(row=>row.activations===5));
  }finally{await new Promise(resolve=>service.close(resolve));}
});
