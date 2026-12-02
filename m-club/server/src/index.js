import { app } from './server.js';
import { notifyShopOwners, validateProductionConfig } from './email-auth.js';
import { pollKaspi } from './kaspi/subscriptions.js';
import { db } from './db.js';

validateProductionConfig();

const port = Number(process.env.PORT ?? 8080);
const host = process.env.MCLUB_HOST ?? '127.0.0.1';
const server = app.listen(port, host);
server.once('listening', () => console.log(`M Club API at http://${host}:${port}`));
server.once('error', async error => {
  console.error('Unable to start M Club API:', error.message);
  process.exitCode = 1;
  await db.end();
});
let checking = false;
const reconcile = setInterval(async () => {
  if (checking) return;
  checking = true;
  try {await pollKaspi();} catch {console.error('Kaspi reconciliation unavailable');}
  finally {checking = false;}
},5000);
reconcile.unref();
let notifying = false;
const notify = setInterval(async () => {
  if (notifying) return;
  notifying = true;
  try {await notifyShopOwners();} catch {console.error('Shop email notification deferred');}
  finally {notifying = false;}
},5000);
notify.unref();
for (const signal of ['SIGINT', 'SIGTERM']) {
  process.once(signal, () => {
    clearInterval(reconcile);
    clearInterval(notify);
    server.close(() => db.end());
  });
}
