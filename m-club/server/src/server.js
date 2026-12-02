import { fileURLToPath } from 'node:url';
import express from 'express';
import { connectionRoutes } from './kaspi/connect.js';
import { subscriptionRoutes } from './kaspi/subscriptions.js';
import { advertising } from './advertising.js';
import { settings } from './app-settings.js';
import { whatsapp } from './whatsapp-auth.js';
import { accounts } from './accounts.js';
import { adCreatives } from './ad-creatives.js';
import { adSettings } from './ad-settings.js';
import { rewardRoutes } from './reward.js';
import { guides } from './guides.js';
import { brands } from './brands.js';
import { feed } from './feed.js';
import { visits } from './visits.js';
import { referrals } from './referrals.js';
import { socialChat } from './social-chat.js';
import { shop } from './shop.js';
import { discounts } from "./discounts.js";
import { catalog } from './catalog.js';
import { db } from './db.js';
import { management } from './management.js';
import { redemptions } from './redemptions.js';

export const app = express();
app.disable('x-powered-by');
const trustedProxies = process.env.MCLUB_TRUST_PROXY?.split(',').map(value => value.trim()).filter(Boolean);
if (trustedProxies?.length) {
  if (trustedProxies.some(value => ['*','true','0.0.0.0/0','::/0'].includes(value))) {
    throw new Error('MCLUB_TRUST_PROXY must list only known proxy addresses or subnets');
  }
  app.set('trust proxy', trustedProxies);
}
app.use((req,res,next) => {
  res.set({'Cache-Control':'no-store','X-Content-Type-Options':'nosniff'});
  const origin = req.get('origin');
  if (origin && process.env.MCLUB_WEB_ORIGINS?.split(',').map(x => x.trim()).includes(origin)) {
    res.set({'Access-Control-Allow-Origin':origin,'Access-Control-Allow-Headers':'Authorization, Content-Type',
      'Access-Control-Allow-Methods':'GET, POST, PUT, PATCH, DELETE, OPTIONS'});
    res.vary('Origin');
    if (req.method === 'OPTIONS') return res.sendStatus(204);
  }
  next();
});
app.use(express.json({limit:'16kb'}));
app.use('/console', (_req,res,next) => {
  res.set('Content-Security-Policy', "default-src 'self'; img-src 'self' data: blob:; media-src 'self' blob:; frame-ancestors 'none'; base-uri 'none'; form-action 'self'");
  next();
}, express.static(fileURLToPath(new URL('../console/', import.meta.url))));
app.use('/v1',catalog,accounts,management,redemptions,settings,whatsapp,advertising,shop,brands,feed,visits,referrals,socialChat,guides,adSettings,adCreatives,rewardRoutes(),discounts,connectionRoutes(),subscriptionRoutes());
app.get('/health',async (_req,res) => {
  try {
    await db.query('SELECT 1 FROM cities LIMIT 1');
    res.json({status:'ok'});
  } catch {
    res.status(503).json({error:'database_unavailable'});
  }
});
const webRoot = process.env.MCLUB_WEB_ROOT;
if (webRoot) app.use(express.static(webRoot));
app.use((_req,res) => res.status(404).json({error:'not_found'}));
app.use((error,_req,res,_next) => {
  const mapped = {'23505':[409,'conflict'],'23503':[400,'invalid_reference'],'22008':[400,'invalid_date']};
  const [status,code] = mapped[error.code] ?? (error.status >= 400 && error.status < 500
    ? [error.status,error.type ?? error.message] : [500,'internal_error']);
  if (status >= 500) console.error(error.name,error.code ?? 'unexpected');
  res.status(status).json({error:code});
});
