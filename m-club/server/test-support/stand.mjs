// Local-only stand. The production image excludes this directory.
import { execFileSync } from 'node:child_process';
import { readFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import { createHmac, randomBytes } from 'node:crypto';

if (process.env.NODE_ENV === 'production' || !/^mclub_[a-z0-9_]+_qa$/.test(process.env.PGDATABASE ?? '') ||
    !['127.0.0.1','localhost'].includes(process.env.PGHOST)) {
  throw new Error('Use a new local PostgreSQL database named mclub_*_qa.');
}
process.env.MCLUB_WHATSAPP_KEY = randomBytes(32).toString('hex');
process.env.MCLUB_PHONE_CODE_KEY = randomBytes(32).toString('hex');
process.env.MCLUB_REAL_REDEMPTIONS = '1';
process.env.MCLUB_ADS_TEST = '1';
const {app} = await import('../src/server.js');
const {db} = await import('../src/db.js');
const {identifier,passwordHash,session} = await import('../src/auth.js');

const password = 'Privora-QA-2026!';
const email = role => `${role}@example.test`;
const buyerPhone = '+77010000010';
const code = '12345678';
const realFetch = globalThis.fetch;
globalThis.fetch = async (target, options) => {
  if (!String(target).startsWith('https://graph.facebook.com/')) return realFetch(target,options);
  if (options.method === 'GET') return Response.json({id:'123456',display_phone_number:'+77010000000'});
  const payload = JSON.parse(options.body);
  if (!/^770100000\d\d$/.test(payload.to)) return new Response(null,{status:403});
  const phone = '+'+payload.to;
  const {rows:[challenge]} = await db.query('SELECT id FROM phone_challenges WHERE phone=$1',[phone]);
  const hashed = createHmac('sha256',Buffer.from(process.env.MCLUB_PHONE_CODE_KEY,'hex'))
    .update(challenge.id+':'+code).digest('hex');
  await db.query('UPDATE phone_challenges SET code_hash=$2 WHERE id=$1',[challenge.id,hashed]);
  return Response.json({messages:[{id:'fixture'}]});
};

for (const file of ['schema','demo']) {
  await db.query(await readFile(new URL('../sql/'+file+'.sql',import.meta.url),'utf8'));
}

const hash=await passwordHash(password);
const ids = {};
for (const role of ['admin','owner','cashier']) {
  const {rows:[row]}=await db.query(`INSERT INTO accounts (id,email,password_hash,role) VALUES ($1,$2,$3,$4)
    ON CONFLICT (email) DO UPDATE SET password_hash=EXCLUDED.password_hash RETURNING id`,
    [identifier(),email(role),hash,role]);
  ids[role]=row.id;
  if (role!=='admin') await db.query("INSERT INTO memberships VALUES ($1,'forma-center') ON CONFLICT DO NOTHING",[row.id]);
}
const adminToken=await session(db,ids.admin);
const ownerToken=await session(db,ids.owner);
const buyerId=identifier();
const {rows:[buyer]}=await db.query(`INSERT INTO accounts (id,phone,role) VALUES ($1,$2,'client')
  ON CONFLICT (phone) DO UPDATE SET phone=EXCLUDED.phone RETURNING id`,[buyerId,buyerPhone]);
const buyerToken=await session(db,buyer.id);
const port=Number(process.env.PORT ?? 8199);
const server=app.listen(port,'127.0.0.1');
await new Promise(resolve=>server.once('listening',resolve));
const base='http://127.0.0.1:'+port;
async function call(path,{method='GET',token,body,bytes,type}={}) {
  const response=await fetch(base+'/v1'+path,{method,headers:{
    ...(token&&{Authorization:'Bearer '+token}),...(type&&{'Content-Type':type}),...(body&&{'Content-Type':'application/json'}),
  },body:bytes ?? (body&&JSON.stringify(body))});
  if (!response.ok) throw Error(method+' '+path+' '+response.status+' '+await response.text());
  return response.status===204 ? null : response.json();
}
await call('/admin/whatsapp',{method:'PUT',token:adminToken,body:{
  phoneNumberId:'123456',accessToken:'local-fixture',templateName:'test',language:'ru',reason:'Изолированные тестовые данные',
}});
const shop='/partner/branches/forma-center/shop/items';
const existing=await call(shop,{token:ownerToken});
if (!existing.length) {
  const media='/partner/brands/forma/media';
  const asset=fileURLToPath(new URL('../../app/assets/coffee.jpg',import.meta.url));
  const bytes=execFileSync('ffmpeg',['-v','error','-loop','1','-i',asset,'-t','3','-vf','scale=640:-2',
    '-c:v','libx264','-pix_fmt','yuv420p','-movflags','frag_keyframe+empty_moov','-f','mp4','pipe:1']);
  const video=await call(media,{method:'POST',token:ownerToken,bytes,type:'video/mp4'});
  const photo=await call(media,{method:'POST',token:ownerToken,bytes:await readFile(asset),type:'image/jpeg'});
  await call('/partner/brands/forma/profile',{method:'PUT',token:ownerToken,body:{
    description:'Тестовое кафе с кофе и свежей выпечкой.',
    clubTerms:'Есть скидка клуба и бронь отдельных столиков.',
    avatarId:photo.id,coverId:photo.id,
  }});
  const post=await call('/partner/brands/forma/posts',{method:'POST',token:ownerToken,body:{
    state:'published',pinned:true,branchId:'forma-center',
    body:'☕ Добро пожаловать в Forma Coffee. Загляните за завтраком или забронируйте столик.',
    media:[video.id,photo.id],
  }});
  const item=await call(shop,{method:'POST',token:ownerToken,body:{
    active:true,kind:'service',title:'Столик у окна',description:'Бронь на час без предоплаты',bookingMinutes:60,price:0,
  }});
  await call(shop,{method:'POST',token:ownerToken,body:{
    active:true,kind:'product',title:'Кофе на вынос',description:'Самовывоз из кафе',price:1200,
  }});
  await call('/admin/branches/forma-center/district',{method:'PUT',token:adminToken,body:{district:'Бостандыкский район'}});
  await call('/me/brands/forma/follow',{method:'PUT',token:buyerToken,body:{following:true}});
  const promotion=await call('/partner/brands/forma/promotions',{method:'POST',token:ownerToken,body:{
    postId:post.id,branchId:'forma-center',cityId:'almaty',bookingItemId:item.id,objective:'booking',
    interests:['coffee'],startsAt:new Date(Date.now()-60000).toISOString(),endsAt:new Date(Date.now()+7*86400000).toISOString(),
    dailyBudget:100,totalBudget:500,
  }});
  await call('/partner/promotions/'+promotion.id+'/state',{method:'PATCH',token:ownerToken,body:{state:'submitted'}});
  await call('/admin/feed-promotions/'+promotion.id+'/moderate',{method:'PATCH',token:adminToken,body:{approved:true,reason:'Стенд'}});
  await call('/admin/feed-promotions/'+promotion.id+'/manual-payment',{method:'POST',token:adminToken,body:{reference:'QA-only'}});
  await call('/partner/promotions/'+promotion.id+'/state',{method:'PATCH',token:ownerToken,body:{state:'active'}});
  await call('/admin/guides',{method:'POST',token:adminToken,body:{
    title:'Гид недели · тест',startsAt:new Date(Date.now()-60000).toISOString(),
    endsAt:new Date(Date.now()+7*86400000).toISOString(),targetPosts:3,minVisits:2,engagement:1,winnersLimit:10,
  }});
  await call('/admin/ad-delivery',{method:'PUT',token:adminToken,body:{patch:{own:true},reason:'Тестовые размещения'}});
  for (const surface of ['hero','footer','feed']) await call('/admin/ad-creatives',{method:'POST',token:adminToken,body:{
    brandId:'forma',branchId:'forma-center',body:'Тестовый баннер · завтраки и бронь в Forma Coffee',
    media:[photo.id],surface,active:true,bookingItemId:item.id,
  }});
  await call('/me/feed/preferences',{method:'PUT',token:buyerToken,body:{city:'almaty',personalization:true,interests:['coffee']}});
}
console.log(`READY ${base} · покупатель ${buyerPhone}, код ${code} · сотрудники owner/cashier/admin@example.test`);
