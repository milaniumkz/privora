import { Router } from 'express';
import { auth, identifier } from './auth.js';
import { db, transaction } from './db.js';
import { integer, one, requireThat, text } from './http.js';
import { audit } from './management.js';
import { brandAccess } from './brand-access.js';
import { production } from './email-auth.js';

export const visits = Router();
const client = auth('client');
const editor = auth('owner','cashier','admin');

// A reservation enters the visit ledger only when the branch completes it.
export const visitLedger = `SELECT q.id::text,'qr' AS kind,q.client_id AS account_id,q.branch_id,
  q.confirmed_at AS at,NULL::uuid AS ad_view_id,q.commercial FROM challenges q
  WHERE q.status='confirmed' AND q.client_id IS NOT NULL
  UNION ALL SELECT s.id::text,'booking',s.account_id,s.branch_id,s.completed_at,s.ad_view_id,true
  FROM shop_orders s WHERE s.booking_confirmed AND s.status='completed' AND s.completed_at IS NOT NULL`;

visits.get('/me/brands/:id/visits',client,async (req,res) => {
  res.json((await db.query(`SELECT v.id,v.kind,b.id AS "branchId",b.name AS branch,v.at,r.id AS "reviewId",r.rating,r.body
    FROM (${visitLedger}) v JOIN branches b ON b.id=v.branch_id
    LEFT JOIN verified_reviews r ON r.source_kind=v.kind AND r.source_id=v.id
    WHERE v.account_id=$2 AND b.organization_id=$1 AND (NOT $3 OR v.commercial)
    ORDER BY v.at DESC LIMIT 50`,[req.params.id,req.user.id,production()])).rows);
});

visits.get('/brands/:id/reviews',async (req,res) => {
  res.json((await db.query(`SELECT r.id,r.rating,r.body,r.reply,r.updated_at AS "updatedAt",b.name AS branch
    FROM verified_reviews r JOIN organizations o ON o.id=r.organization_id JOIN branches b ON b.id=r.branch_id
    WHERE o.id=$1 AND o.active AND o.verified AND r.hidden_reason IS NULL
    AND EXISTS (SELECT 1 FROM (${visitLedger}) v WHERE v.kind=r.source_kind AND v.id=r.source_id AND (NOT $2 OR v.commercial))
    ORDER BY r.updated_at DESC LIMIT 100`,[req.params.id,production()])).rows);
});

visits.put('/me/brands/:id/review',client,async (req,res) => {
  const {visitId,kind} = req.body ?? {};
  const rating = integer(req.body?.rating,1,5);
  const body = text(req.body?.body,1000);
  requireThat(['qr','booking'].includes(kind),400,'invalid_visit');
  await transaction(async c => {
    requireThat(await one(c,'SELECT id FROM accounts WHERE id=$1 AND active FOR UPDATE',[req.user.id]),401,'invalid_session');
    const v = await one(c,`SELECT v.branch_id FROM (${visitLedger}) v JOIN branches b ON b.id=v.branch_id
      JOIN organizations o ON o.id=b.organization_id WHERE v.id=$1 AND v.kind=$2 AND v.account_id=$3 AND b.organization_id=$4
      AND o.active AND o.verified AND (NOT $5 OR v.commercial)`,[visitId,kind,req.user.id,req.params.id,production()]);
    requireThat(v,403,'confirmed_visit_required');
    await c.query(`INSERT INTO verified_reviews (id,organization_id,branch_id,account_id,source_kind,source_id,rating,body)
      VALUES ($1,$2,$3,$4,$5,$6,$7,$8) ON CONFLICT (source_kind,source_id) DO UPDATE
      SET rating=EXCLUDED.rating,body=EXCLUDED.body,updated_at=now()
      WHERE verified_reviews.account_id=EXCLUDED.account_id`,
    [identifier(),req.params.id,v.branch_id,req.user.id,kind,visitId,rating,body]);
  });
  res.sendStatus(204);
});

visits.put('/partner/brands/:id/reviews/:review/reply',editor,async (req,res) => {
  await transaction(async c => {
    await brandAccess(c,req.user,req.params.id,'editorial');
    requireThat(await one(c,`UPDATE verified_reviews SET reply=$3 WHERE organization_id=$1 AND id::text=$2
      AND hidden_reason IS NULL RETURNING id`,[req.params.id,req.params.review,text(req.body?.body,1000)]),404,'review_not_found');
    await audit(c,req.user,'review.replied',req.params.review);
  });
  res.sendStatus(204);
});

visits.put('/reviews/:id/report',auth('client','owner','cashier','admin'),async (req,res) => {
  const row = await one(db,`INSERT INTO review_reports (review_id,account_id,reason)
    SELECT id,$2,$3 FROM verified_reviews WHERE id::text=$1 AND hidden_reason IS NULL
    ON CONFLICT (review_id,account_id) DO UPDATE SET reason=EXCLUDED.reason,resolved_at=NULL RETURNING review_id`,
    [req.params.id,req.user.id,text(req.body?.reason,500)]);
  requireThat(row,404,'review_not_found');
  res.sendStatus(204);
});
visits.get('/admin/review-reports',auth('admin'),async (_req,res) => {
  res.json((await db.query(`SELECT r.id,r.organization_id,r.rating,r.body,r.hidden_reason,
    array_agg(p.reason) AS reasons FROM review_reports p JOIN verified_reviews r ON r.id=p.review_id
    WHERE p.resolved_at IS NULL GROUP BY r.id LIMIT 100`)).rows);
});
visits.patch('/admin/verified-reviews/:id',auth('admin'),async (req,res) => {
  const {hide} = req.body ?? {};
  requireThat(typeof hide==='boolean',400,'invalid_status');
  const reason = text(req.body?.reason,500);
  await transaction(async c => {
    const review = await one(c,'UPDATE verified_reviews SET hidden_reason=$2 WHERE id::text=$1 RETURNING id',
      [req.params.id,hide ? reason : null]);
    requireThat(review,404,'review_not_found');
    await c.query('UPDATE review_reports SET resolved_at=now() WHERE review_id=$1',[review.id]);
    await audit(c,req.user,'review.moderated',review.id,reason);
  });
  res.sendStatus(204);
});
