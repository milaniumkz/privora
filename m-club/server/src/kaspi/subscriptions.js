import { Router } from 'express';
import { auth, identifier } from '../auth.js';
import { db, transaction } from '../db.js';
import { integer, one, requireThat, text } from '../http.js';
import { audit, branchAccess } from '../management.js';
import { brandAccess } from '../brand-access.js';
import { bankAmount, enabled, loadKaspi, makeBank } from './connect.js';

const client = auth('client');
const admin = auth('admin');
const validMonths = value => {
  const months = Number(value);
  requireThat([1,6,12].includes(months),400,'invalid_subscription_plan');
  return months;
};
const paymentView = row => ({id:row.id,months:row.months,campaignId:row.campaign_id,promotionId:row.promotion_id,amount:row.amount,status:row.state,
  paymentUrl:row.state === 'pending' ? row.payment_url : null});
const terminal = new Set(['QrTokenDiscarded','Expired','Cancelled','CancelledByUser','NotConfirmedByUser',
  'CancelledByExternalSource','ProcessingFailed','Rejected','InsufficientFunds','InsufficientFundsError','Error']);

async function settle(row) {
  await transaction(async c => {
    const account = await one(c,'SELECT active FROM accounts WHERE id=$1 FOR UPDATE',[row.account_id]);
    const paid = await one(c,`UPDATE subscription_payments SET state='paid',paid_at=clock_timestamp()
      WHERE id=$1 AND state='pending' RETURNING account_id,months,campaign_id,promotion_id`,[row.id]);
    if (!paid || paid.campaign_id || paid.promotion_id || !account?.active) return;
    await c.query(`INSERT INTO entitlements (account_id,expires_at,commercial)
      VALUES ($1,now()+make_interval(months=>$2),true)
      ON CONFLICT (account_id) DO UPDATE SET expires_at=
        (CASE WHEN entitlements.commercial THEN greatest(now(),entitlements.expires_at) ELSE now() END)
        +make_interval(months=>$2), commercial=true`,[paid.account_id,paid.months]);
  });
}

export async function bankReady(connection = db) {
  return enabled() && Boolean((await loadKaspi(connection)).session?.tokenSN);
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
    res.json((await db.query(`SELECT id,months,campaign_id,amount,state,bank_id,organization_id,created_at,paid_at
      FROM subscription_payments ORDER BY created_at DESC LIMIT 100`)).rows);
  });
  router.get('/me/subscription/payment',client,async (req,res) => {
    const row = await one(db,`SELECT * FROM subscription_payments WHERE account_id=$1 AND campaign_id IS NULL AND promotion_id IS NULL
      ORDER BY created_at DESC LIMIT 1`,[req.user.id]);
    res.json(row ? paymentView(row) : null);
  });
  async function createOrder(req,res,months,campaignId,promotionId = null) {
    const reserved = await transaction(async c => {
      await c.query('SELECT pg_advisory_xact_lock_shared(7,1)');
      requireThat(await one(c,'SELECT id FROM accounts WHERE id=$1 AND active FOR UPDATE',[req.user.id]),
        401,'invalid_session');
      let amount;
      let existing;
      if (promotionId) {
        const promotion = await one(c,'SELECT * FROM feed_promotions WHERE id::text=$1 FOR UPDATE',[promotionId]);
        requireThat(promotion,404,'campaign_not_found');
        await brandAccess(c,req.user,promotion.organization_id,'advertising');
        existing = await one(c,`SELECT * FROM subscription_payments WHERE promotion_id=$1
          AND state IN ('creating','unknown','pending','paid')`,[promotion.id]);
        if (existing) return {row:existing};
        requireThat(promotion.state==='approved' && !promotion.manual_paid_at && promotion.ends_at>Date.now(),
          409,'campaign_not_payable');
        amount = promotion.total_budget;
        promotionId = promotion.id;
      } else if (campaignId) {
        const campaign = await one(c,'SELECT * FROM campaigns WHERE id::text=$1 FOR UPDATE',[campaignId]);
        requireThat(campaign,404,'campaign_not_found');
        await branchAccess(c,req.user,campaign.branch_id);
        existing = await one(c,`SELECT * FROM subscription_payments WHERE campaign_id=$1
          AND state IN ('creating','unknown','pending','paid')`,[campaign.id]);
        if (existing) return {row:existing};
        requireThat(campaign.status === 'approved' && campaign.fee > 0,409,'campaign_not_payable');
        amount = campaign.fee;
        campaignId = campaign.id;
      } else {
        existing = await one(c,`SELECT * FROM subscription_payments WHERE account_id=$1 AND campaign_id IS NULL AND promotion_id IS NULL
          AND state IN ('creating','unknown','pending')`,[req.user.id]);
        if (existing) return {row:existing};
        const plan = await one(c,'SELECT amount FROM subscription_plans WHERE months=$1 AND active',[months]);
        requireThat(plan,404,'subscription_plan_unavailable');
        amount = plan.amount;
      }
      requireThat(enabled(),503,'kaspi_not_connected');
      const state = await loadKaspi(c);
      requireThat(state.session?.tokenSN,503,'kaspi_not_connected');
      const row = await one(c,`INSERT INTO subscription_payments (id,account_id,months,campaign_id,amount,organization_id,state,promotion_id)
        VALUES ($1,$2,$3,$4,$5,$6,'creating',$7) RETURNING *`,[identifier(),req.user.id,months,campaignId,amount,state.session.organizationId,promotionId]);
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
  }
  router.post('/me/subscription/payment',client,(req,res) => createOrder(req,res,validMonths(req.body?.months),null));
  router.post('/partner/campaigns/:id/payment',auth('owner','admin'),(req,res) => createOrder(req,res,null,req.params.id));
  router.post('/partner/promotions/:id/payment',auth('owner','cashier','admin'),
    (req,res) => createOrder(req,res,null,null,req.params.id));
  return router;
}
