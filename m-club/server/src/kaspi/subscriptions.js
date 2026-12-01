import { Router } from 'express';
import { auth, identifier } from '../auth.js';
import { db, transaction } from '../db.js';
import { integer, one, requireThat, text } from '../http.js';
import { audit } from '../management.js';
import { bankAmount, enabled, loadKaspi, makeBank } from './connect.js';

const client = auth('client');
const admin = auth('admin');
const validMonths = value => {
  const months = Number(value);
  requireThat([1,6,12].includes(months),400,'invalid_subscription_plan');
  return months;
};
const paymentView = row => ({id:row.id,months:row.months,amount:row.amount,status:row.state,
  paymentUrl:row.state === 'pending' ? row.payment_url : null});
const terminal = new Set(['QrTokenDiscarded','Expired','Cancelled','CancelledByUser','NotConfirmedByUser',
  'CancelledByExternalSource','ProcessingFailed','Rejected','InsufficientFunds','InsufficientFundsError','Error']);

async function settle(row) {
  await transaction(async c => {
    const paid = await one(c,`UPDATE subscription_payments SET state='paid',paid_at=clock_timestamp()
      WHERE id=$1 AND state='pending' RETURNING account_id,months`,[row.id]);
    if (!paid) return;
    await c.query(`INSERT INTO entitlements (account_id,expires_at,commercial)
      VALUES ($1,now()+make_interval(months=>$2),true)
      ON CONFLICT (account_id) DO UPDATE SET expires_at=
        (CASE WHEN entitlements.commercial THEN greatest(now(),entitlements.expires_at) ELSE now() END)
        +make_interval(months=>$2), commercial=true`,[paid.account_id,paid.months]);
  });
}

export async function pollKaspi(bank = makeBank) {
  if (!enabled()) return;
  // A restart during creation leaves an ambiguous charge attempt for an administrator.
  await db.query(`UPDATE subscription_payments SET state='unknown'
    WHERE state='creating' AND created_at<now()-interval '2 minutes'`);
  const state = await loadKaspi();
  if (!state.session?.tokenSN) return;
  const {organizationId,organizationIin} = state.session;
  const {rows} = await db.query(`WITH due AS (
    SELECT id FROM subscription_payments WHERE state='pending' AND organization_id=$1 AND next_check_at<=now()
    ORDER BY next_check_at LIMIT 4 FOR UPDATE SKIP LOCKED
  ) UPDATE subscription_payments p SET next_check_at=clock_timestamp()+
    CASE WHEN p.created_at>now()-interval '15 minutes' THEN interval '15 seconds' ELSE interval '5 minutes' END
    FROM due WHERE p.id=due.id RETURNING p.*`,[organizationId]);
  const provider = bank(state.identity);
  await Promise.all(rows.map(async row => {
    try {
      const status = await provider.testLinkStatus(state.session,row.bank_id);
      const id = status.QrOperationId ?? status.Id;
      if (id != null && String(id) !== '0' && String(id) !== row.bank_id) return;
      if (status.Status === 'Processed' && String(id) === row.bank_id) {
        const detail = await provider.qrOperationDetails(state.session,row.bank_id);
        if (String(detail.QrOperationId ?? detail.Id) === row.bank_id
          && String(detail.OrganizationIdn) === organizationIin
          && bankAmount(detail.Amount) === row.amount
          && (status.Amount == null || bankAmount(status.Amount) === row.amount)) {
          await settle(row);
        }
      } else if (terminal.has(status.Status) && String(id) === row.bank_id) {
        await db.query("UPDATE subscription_payments SET state='closed' WHERE id=$1 AND state='pending'",[row.id]);
      }
    } catch {
      // A transport failure or unreadable bank response is never a paid or closed status.
    }
  }));
}

export function subscriptionRoutes(bank = makeBank) {
  const router = Router();
  router.get('/subscription/plans',async (_req,res) => {
    const state = enabled() ? await loadKaspi() : {};
    res.json({available:Boolean(state.session?.tokenSN),
      nativeEnabled:process.env.MCLUB_KASPI_NATIVE === '1',
      plans:(await db.query('SELECT months,amount FROM subscription_plans WHERE active ORDER BY months')).rows});
  });
  router.get('/admin/subscription/plans',admin,async (_req,res) => {
    res.json((await db.query('SELECT * FROM subscription_plans ORDER BY months')).rows);
  });
  router.put('/admin/subscription/plans/:months',admin,async (req,res) => {
    const months = validMonths(req.params.months);
    const amount = integer(req.body?.amount,1,1_000_000);
    const active = req.body?.active;
    requireThat(typeof active === 'boolean',400,'invalid_subscription_plan');
    const saved = await transaction(async c => {
      const row = await one(c,`INSERT INTO subscription_plans VALUES ($1,$2,$3)
        ON CONFLICT (months) DO UPDATE SET amount=EXCLUDED.amount,active=EXCLUDED.active RETURNING *`,[months,amount,active]);
      await audit(c,req.user,'subscription.plan_saved',months,text(req.body?.reason,300));
      return row;
    });
    res.json(saved);
  });
  router.get('/admin/subscription/payments',admin,async (_req,res) => {
    res.json((await db.query(`SELECT id,months,amount,state,bank_id,organization_id,created_at,paid_at
      FROM subscription_payments ORDER BY created_at DESC LIMIT 100`)).rows);
  });
  router.get('/me/subscription/payment',client,async (req,res) => {
    const row = await one(db,`SELECT * FROM subscription_payments WHERE account_id=$1
      ORDER BY created_at DESC LIMIT 1`,[req.user.id]);
    res.json(row ? paymentView(row) : null);
  });
  router.post('/me/subscription/payment',client,async (req,res) => {
    const months = validMonths(req.body?.months);
    const reserved = await transaction(async c => {
      await c.query('SELECT pg_advisory_xact_lock_shared(7,1)');
      await c.query('SELECT id FROM accounts WHERE id=$1 FOR UPDATE',[req.user.id]);
      const existing = await one(c,`SELECT * FROM subscription_payments WHERE account_id=$1
        AND state IN ('creating','unknown','pending')`,[req.user.id]);
      if (existing) return {row:existing};
      requireThat(enabled(),503,'kaspi_not_connected');
      const state = await loadKaspi(c);
      requireThat(state.session?.tokenSN,503,'kaspi_not_connected');
      const plan = await one(c,'SELECT amount FROM subscription_plans WHERE months=$1 AND active',[months]);
      requireThat(plan,404,'subscription_plan_unavailable');
      const row = await one(c,`INSERT INTO subscription_payments (id,account_id,months,amount,organization_id,state)
        VALUES ($1,$2,$3,$4,$5,'creating') RETURNING *`,[identifier(),req.user.id,months,plan.amount,state.session.organizationId]);
      return {row,state};
    });
    if (!reserved.state) return res.json(paymentView(reserved.row));
    const {row,state} = reserved;
    try {
      const link = await bank(state.identity).createPaymentLink(state.session,{amount:row.amount});
      const updated = await one(db,`UPDATE subscription_payments SET bank_id=$2,payment_url=$3,state='pending'
        WHERE id=$1 AND state='creating' RETURNING *`,[row.id,link.operationId,link.paymentUrl]);
      if (updated) return res.json(paymentView(updated));
    } catch {
      // An ambiguous bank response must never result in a second payment link.
    }
    const unknown = await one(db,`UPDATE subscription_payments SET state='unknown'
      WHERE id=$1 AND state IN ('creating','unknown') RETURNING *`,[row.id]);
    const current = unknown ?? await one(db,'SELECT * FROM subscription_payments WHERE id=$1',[row.id]);
    res.json(paymentView(current));
  });
  return router;
}
