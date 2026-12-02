import { Router } from 'express';
import { auth, identifier } from './auth.js';
import { db, transaction } from './db.js';
import { integer, one, requireThat, text } from './http.js';
import { audit } from './management.js';
import { isoDate } from './brand-access.js';
import { production } from './email-auth.js';
import { visitLedger } from './visits.js';

export const guides = Router();
const client = auth('client');
const admin = auth('admin');
const active = 'starts_at<=now() AND ends_at>now()';
const fields = `id,title,starts_at AS "startsAt",ends_at AS "endsAt",target_posts AS "targetPosts",
  min_visits AS "minVisits",engagement,winners_limit AS "winnersLimit"`;
const reviewPeriod = `EXISTS (SELECT 1 FROM (${visitLedger}) v WHERE v.id=e.visit_id AND v.kind=e.visit_kind
  AND v.account_id=e.account_id AND v.branch_id=e.branch_id AND (NOT $3 OR v.commercial))`;
const qualified = `SELECT e.id,${reviewPeriod} AS visited FROM guide_entries e JOIN guide_periods p ON p.id=e.period_id
  WHERE e.period_id=$1 AND e.account_id=$2 AND e.state='approved'
    AND (SELECT count(DISTINCT a.account_id) FROM guide_reactions a JOIN accounts r ON r.id=a.account_id
      WHERE a.entry_id=e.id AND a.account_id<>e.account_id AND r.active AND r.phone IS NOT NULL)>=p.engagement`;

guides.get('/guides/current',async (_req,res) => {
  res.json({period:await one(db,`SELECT ${fields} FROM guide_periods WHERE ${active} ORDER BY starts_at DESC LIMIT 1`) ?? null});
});
guides.get('/guides/:id/entries',async (req,res) => {
  res.json((await db.query(`SELECT e.id,e.brand_id AS "brandId",e.body,o.name AS brand,
    ${reviewPeriod} AS visited,EXISTS (SELECT 1 FROM guide_winners w WHERE w.period_id=e.period_id AND w.account_id=e.account_id) AS rewarded
    FROM guide_entries e JOIN organizations o ON o.id=e.brand_id JOIN branches b ON b.id=e.branch_id
    WHERE e.period_id::text=$1 AND b.city_id=$2 AND e.state='approved' AND o.active AND o.verified AND b.active
    ORDER BY e.created_at DESC LIMIT 60`,[req.params.id,req.query.city,production()])).rows);
});
guides.get('/me/guides/:id',client,async (req,res) => {
  const period = await one(db,`SELECT ${fields} FROM guide_periods WHERE id::text=$1`,[req.params.id]);
  requireThat(period,404,'guide_period_not_found');
  const progress = await one(db,`SELECT count(*)::int AS posts,count(*) FILTER (WHERE visited)::int AS visits
    FROM (${qualified}) entries`,[period.id,req.user.id,production()]);
  const entries = await db.query(`SELECT e.id,o.name AS brand,e.body,e.reason,e.state FROM guide_entries e
    JOIN organizations o ON o.id=e.brand_id WHERE e.period_id=$1 AND e.account_id=$2 ORDER BY e.created_at DESC`,
  [period.id,req.user.id]);
  const win = await one(db,'SELECT 1 FROM guide_winners WHERE period_id=$1 AND account_id=$2',[period.id,req.user.id]);
  res.json({entries:entries.rows,...progress,rewarded:Boolean(win)});
});
guides.post('/me/guides/:id/entries',client,async (req,res) => {
  const {branchId,visitId,kind} = req.body ?? {};
  requireThat(!visitId || ['qr','booking'].includes(kind),400,'invalid_visit');
  const body = text(req.body?.body,1500);
  const row = await transaction(async c => {
    const period = await one(c,`SELECT id FROM guide_periods WHERE id::text=$1 AND ${active}`,[req.params.id]);
    requireThat(period,409,'guide_period_closed');
    const branch = await one(c,`SELECT b.id,o.id AS brand FROM branches b JOIN organizations o ON o.id=b.organization_id
      WHERE b.id=$1 AND b.active AND o.active AND o.verified`,[branchId]);
    requireThat(branch,404,'branch_not_found');
    if (visitId) {
      requireThat(await one(c,`SELECT 1 FROM (${visitLedger}) v WHERE v.id=$1 AND v.kind=$2 AND v.branch_id=$3
        AND v.account_id=$4 AND (NOT $5 OR v.commercial)`,[visitId,kind,branch.id,req.user.id,production()]),
      403,'confirmed_visit_required');
    }
    const entry = await one(c,`INSERT INTO guide_entries (id,period_id,account_id,brand_id,branch_id,body,visit_kind,visit_id)
      VALUES ($1,$2,$3,$4,$5,$6,$7,$8) ON CONFLICT (period_id,account_id,brand_id)
      DO UPDATE SET branch_id=EXCLUDED.branch_id,body=EXCLUDED.body,visit_kind=EXCLUDED.visit_kind,visit_id=EXCLUDED.visit_id,
        state='pending',reason=NULL WHERE guide_entries.state IN ('rejected','deleted') RETURNING id`,
    [identifier(),period.id,req.user.id,branch.brand,branch.id,body,visitId ? kind : null,visitId ?? null]);
    requireThat(entry,409,'guide_duplicate');
    return entry;
  });
  res.status(201).json(row);
});
guides.delete('/me/guides/entries/:id',client,async (req,res) => {
  const row = await one(db,`UPDATE guide_entries SET state='deleted' WHERE id::text=$1 AND account_id=$2 RETURNING id`,
    [req.params.id,req.user.id]);
  requireThat(row,404,'guide_entry_not_found');
  res.sendStatus(204);
});
guides.put('/guides/entries/:id/action',client,async (req,res) => {
  const {action,saved} = req.body ?? {};
  requireThat(['save','plan'].includes(action) && typeof saved==='boolean',400,'invalid_input');
  if (saved) {
    await db.query(`INSERT INTO guide_reactions SELECT e.id,$2,$3 FROM guide_entries e
      JOIN guide_periods p ON p.id=e.period_id WHERE e.id::text=$1 AND e.state='approved' AND e.account_id<>$2 AND p.ends_at>now()
      ON CONFLICT DO NOTHING`,[req.params.id,req.user.id,action]);
  } else {
    await db.query('DELETE FROM guide_reactions WHERE entry_id::text=$1 AND account_id=$2 AND action=$3',
      [req.params.id,req.user.id,action]);
  }
  res.sendStatus(204);
});
guides.post('/admin/guides',admin,async (req,res) => {
  const body = req.body ?? {};
  const title = text(body.title,100);
  const starts = isoDate(body.startsAt), ends = isoDate(body.endsAt);
  requireThat(ends>starts,400,'invalid_dates');
  const target = integer(body.targetPosts,3,30), visits = integer(body.minVisits,2,target);
  const goal = integer(body.engagement,0,1000), winners = integer(body.winnersLimit,1,10000);
  const saved = await one(db,`INSERT INTO guide_periods VALUES ($1,$2,$3,$4,$5,$6,$7,$8) RETURNING ${fields}`,
    [identifier(),title,starts,ends,target,visits,goal,winners]);
  res.status(201).json(saved);
});
guides.get('/admin/guides/entries',admin,async (_req,res) => {
  res.json((await db.query(`SELECT e.id,e.period_id,e.account_id,e.brand_id,e.body,e.state,e.reason
    FROM guide_entries e WHERE state<>'deleted' ORDER BY (state='pending') DESC,created_at DESC LIMIT 100`)).rows);
});
guides.patch('/admin/guides/entries/:id',admin,async (req,res) => {
  const {approved} = req.body ?? {};
  requireThat(typeof approved==='boolean',400,'invalid_status');
  const reason = text(req.body.reason,500);
  await transaction(async c => {
    const row = await one(c,`UPDATE guide_entries SET state=$2,reason=$3
      WHERE id::text=$1 AND state IN ('pending','approved') RETURNING id`,
    [req.params.id,approved?'approved':'rejected',reason]);
    requireThat(row,404,'guide_entry_not_found');
    await audit(c,req.user,'guide.entry_moderated',row.id,reason);
  });
  res.sendStatus(204);
});
guides.put('/admin/guides/:id/winners/:account',admin,async (req,res) => {
  const reason = text(req.body?.reason,300);
  await transaction(async c => {
    const period = await one(c,'SELECT * FROM guide_periods WHERE id::text=$1 FOR UPDATE',[req.params.id]);
    requireThat(period && period.starts_at<=Date.now(),404,'guide_period_not_found');
    const account = await one(c,"SELECT id FROM accounts WHERE id::text=$1 AND role='client' AND active FOR UPDATE",[req.params.account]);
    requireThat(account,404,'account_not_found');
    if (await one(c,'SELECT 1 FROM guide_winners WHERE period_id=$1 AND account_id=$2',[period.id,account.id])) return;
    const winners = await one(c,'SELECT count(*)::int AS count FROM guide_winners WHERE period_id=$1',[period.id]);
    const progress = await one(c,`SELECT count(*)::int AS posts,count(*) FILTER (WHERE visited)::int AS visits
      FROM (${qualified}) entries`,[period.id,account.id,production()]);
    requireThat(winners.count<period.winners_limit && progress.posts>=period.target_posts && progress.visits>=period.min_visits,
      409,'guide_requirements_unmet');
    await c.query('INSERT INTO guide_winners (period_id,account_id) VALUES ($1,$2)',[period.id,account.id]);
    await c.query(`INSERT INTO entitlements (account_id,expires_at,commercial) VALUES ($1,now()+interval '1 month',true)
      ON CONFLICT (account_id) DO UPDATE SET expires_at=(CASE WHEN entitlements.commercial THEN
      greatest(entitlements.expires_at,now()) ELSE now() END)+interval '1 month',commercial=true`,[account.id]);
    await audit(c,req.user,'guide.reward_granted',period.id,reason);
  });
  res.sendStatus(204);
});
