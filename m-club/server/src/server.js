import express from 'express';
import { accounts } from './accounts.js';
import { catalog } from './catalog.js';
import { db } from './db.js';
import { management } from './management.js';
import { redemptions } from './redemptions.js';

export const app = express();
app.disable('x-powered-by');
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
app.use('/v1',catalog,accounts,management,redemptions);
app.get('/health',async (_req,res) => {
  try {
    await db.query('SELECT 1 FROM cities LIMIT 1');
    res.json({status:'ok'});
  } catch {
    res.status(503).json({error:'database_unavailable'});
  }
});
app.use((_req,res) => res.status(404).json({error:'not_found'}));
app.use((error,_req,res,_next) => {
  const mapped = {'23505':[409,'conflict'],'23503':[400,'invalid_reference'],'22008':[400,'invalid_date']};
  const [status,code] = mapped[error.code] ?? (error.status >= 400 && error.status < 500
    ? [error.status,error.type ?? error.message] : [500,'internal_error']);
  if (status >= 500) console.error(error.name,error.code ?? 'unexpected');
  res.status(status).json({error:code});
});
