import { Router } from 'express';
import { auth, identifier, passwordHash } from './auth.js';
import { credentials } from './accounts.js';
import { db, transaction } from './db.js';
import { integer, one, requireThat, slug, text } from './http.js';

export const management = Router();
const admin = auth('admin');
const owner = auth('owner','admin');
export const audit = (c, user, action, target, reason = null) => c.query(
  'INSERT INTO audit (actor_id,action,target,reason) VALUES ($1,$2,$3,$4)',[user.id,action,String(target),reason]);

export async function branchAccess(c, user, branchId) {
  const branch = await one(c,`SELECT b.* FROM branches b WHERE b.id=$1 AND
    ($2='admin' OR EXISTS (SELECT 1 FROM memberships WHERE account_id=$3 AND branch_id=b.id))`,
    [branchId,user.role,user.id]);
  requireThat(branch,404,'branch_not_found');
  return branch;
}

management.put('/admin/cities/:id',admin,async (req,res) => {
  const id = slug(req.params.id);
  const name = text(req.body?.name);
  const reason = text(req.body?.reason,300);
  const city = await transaction(async c => {
    const saved = await one(c,`INSERT INTO cities (id,name) VALUES ($1,$2)
      ON CONFLICT (id) DO UPDATE SET name=EXCLUDED.name RETURNING id,name`,[id,name]);
    await audit(c,req.user,'city.saved',id,reason);
    return saved;
  });
  res.json(city);
});

management.post('/admin/partners', admin, async (req,res) => {
  const id = slug(req.body?.id);
  await transaction(async c => {
    await c.query('INSERT INTO organizations (id,name) VALUES ($1,$2)',[id,text(req.body.name)]);
    await audit(c,req.user,'partner.created',id);
  });
  res.status(201).json({id});
});

management.get('/admin/partners', admin, async (_req,res) => {
  res.json((await db.query('SELECT * FROM organizations ORDER BY id')).rows);
});

management.patch('/admin/partners/:id', admin, async (req,res) => {
  const {active,reason} = req.body ?? {};
  requireThat(typeof active === 'boolean',400,'invalid_status');
  await transaction(async c => {
    const partner = await one(c,'UPDATE organizations SET active=$2 WHERE id=$1 RETURNING id',[req.params.id,active]);
    requireThat(partner,404,'partner_not_found');
    if (!active) await c.query(`UPDATE challenges ch SET status='cancelled' FROM branches b
      WHERE ch.branch_id=b.id AND b.organization_id=$1 AND ch.status IN ('issued','reserved')`,[partner.id]);
    await audit(c,req.user,'partner.status',partner.id,text(reason));
  });
  res.sendStatus(204);
});

function branchCoordinates(body) {
  const {latitude,longitude} = body;
  if (latitude === undefined && longitude === undefined) return [null,null,false];
  requireThat((latitude === null && longitude === null) ||
    (Number.isFinite(latitude) && Math.abs(latitude)<=85.0511 &&
      Number.isFinite(longitude) && Math.abs(longitude)<=180),400,'invalid_coordinates');
  return [latitude,longitude,true];
}

management.post('/admin/branches', admin, async (req,res) => {
  const b = req.body ?? {};
  const id = slug(b.id);
  requireThat([b.x,b.y].every(value => typeof value === 'number' && value >= 0 && value <= 1),400,'invalid_coordinates');
  await transaction(async c => {
    await c.query(`INSERT INTO branches (id,organization_id,city_id,name,address,hours,phone,x,y,latitude,longitude)
      VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11)`,
      [id,slug(b.organizationId),slug(b.cityId),text(b.name),text(b.address),text(b.hours),text(b.phone),b.x,b.y,...branchCoordinates(b).slice(0,2)]);
    await audit(c,req.user,'branch.created',id);
  });
  res.status(201).json({id});
});

management.patch('/admin/branches/:id/details',admin,async (req,res) => {
  const b = req.body ?? {};
  requireThat([b.x,b.y].every(value => typeof value === 'number' && value >= 0 && value <= 1),400,'invalid_coordinates');
  const branch = await transaction(async c => {
    const saved = await one(c,`UPDATE branches SET city_id=$2,name=$3,address=$4,hours=$5,phone=$6,x=$7,y=$8,
        latitude=CASE WHEN $11 THEN $9 ELSE latitude END, longitude=CASE WHEN $11 THEN $10 ELSE longitude END
      WHERE id=$1 RETURNING id,name,city_id,address,hours,phone,x,y,latitude,longitude`,
    [req.params.id,slug(b.cityId),text(b.name),text(b.address),text(b.hours),text(b.phone),b.x,b.y,...branchCoordinates(b)]);
    requireThat(saved,404,'branch_not_found');
    await audit(c,req.user,'branch.details',saved.id,text(b.reason,300));
    return saved;
  });
  res.json(branch);
});

management.patch('/admin/branches/:id', admin, async (req,res) => {
  const {active,reason} = req.body ?? {};
  requireThat(typeof active === 'boolean',400,'invalid_status');
  await transaction(async c => {
    const branch = await one(c,'UPDATE branches SET active=$2 WHERE id=$1 RETURNING id',[req.params.id,active]);
    requireThat(branch,404,'branch_not_found');
    if (!active) await c.query("UPDATE challenges SET status='cancelled' WHERE branch_id=$1 AND status IN ('issued','reserved')",[branch.id]);
    await audit(c,req.user,'branch.status',branch.id,text(reason));
  });
  res.sendStatus(204);
});

management.get('/partner/branches', auth('owner','cashier','admin'), async (req,res) => {
  res.json((await db.query(`SELECT b.* FROM branches b WHERE $1='admin' OR EXISTS
    (SELECT 1 FROM memberships m WHERE m.account_id=$2 AND m.branch_id=b.id) ORDER BY b.id`,[req.user.role,req.user.id])).rows);
});

management.post('/partner/branches/:branch/staff', owner, async (req,res) => {
  const {email,password} = credentials(req.body);
  const role = req.body.role;
  requireThat(role === 'cashier' || (req.user.role === 'admin' && role === 'owner'),400,'invalid_role');
  const id = identifier();
  const hash = await passwordHash(password);
  await transaction(async c => {
    const branch = await branchAccess(c,req.user,req.params.branch);
    await c.query('INSERT INTO accounts (id,email,password_hash,role) VALUES ($1,$2,$3,$4)',[id,email,hash,role]);
    await c.query('INSERT INTO memberships VALUES ($1,$2)',[id,branch.id]);
    await audit(c,req.user,'staff.created',id,text(req.body.reason));
  });
  res.status(201).json({id});
});

management.delete('/partner/branches/:branch/staff/:id', owner, async (req,res) => {
  await transaction(async c => {
    const branch = await branchAccess(c,req.user,req.params.branch);
    const row = await one(c,`DELETE FROM memberships m USING accounts a WHERE m.account_id=a.id
      AND a.id::text=$1 AND m.branch_id=$2 AND (a.role='cashier' OR $3='admin') RETURNING m.account_id`,
      [req.params.id,branch.id,req.user.role]);
    requireThat(row,404,'staff_not_found');
    await audit(c,req.user,'staff.revoked',row.account_id,text(req.body?.reason));
  });
  res.sendStatus(204);
});

management.get('/partner/branches/:branch/staff', owner, async (req,res) => {
  const branch = await branchAccess(db,req.user,req.params.branch);
  const {rows} = await db.query(`SELECT a.id,a.email,a.role,a.active FROM accounts a JOIN memberships m ON m.account_id=a.id
    WHERE m.branch_id=$1 AND ($2='admin' OR a.role='cashier') ORDER BY a.email`,[branch.id,req.user.role]);
  res.json(rows);
});

management.get('/partner/branches/:branch/offers', auth('owner','cashier','admin'), async (req,res) => {
  const branch = await branchAccess(db,req.user,req.params.branch);
  res.json((await db.query(`SELECT v.* FROM offer_versions v JOIN offers o ON o.id=v.offer_id
    WHERE o.branch_id=$1 AND ($2 <> 'cashier' OR v.status='published') ORDER BY v.id DESC`,[branch.id,req.user.role])).rows);
});

management.post('/partner/branches/:branch/offers/:offer/versions', owner, async (req,res) => {
  const b = req.body ?? {};
  const offer = slug(req.params.offer);
  requireThat(['coffee','beauty','auto'].includes(b.category),400,'invalid_category');
  requireThat(['coffee.jpg','spa.jpg','auto.jpg'].includes(b.image),400,'invalid_image');
  const parseTime = value => {
    if (value == null) return null;
    requireThat(typeof value === 'string'
      && /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,3})?(?:Z|[+-]\d{2}:\d{2})$/.test(value)
      && Number.isFinite(Date.parse(value)),400,'invalid_offer_time');
    return new Date(value);
  };
  const startsAt = parseTime(b.startsAt);
  const endsAt = parseTime(b.endsAt);
  requireThat(!startsAt || !endsAt || startsAt < endsAt,400,'invalid_offer_window');
  const limit = value => value == null ? null : integer(value,1,100000000);
  const row = await transaction(async c => {
    const branch = await branchAccess(c,req.user,req.params.branch);
    await c.query('INSERT INTO offers VALUES ($1,$2) ON CONFLICT DO NOTHING',[offer,branch.id]);
    requireThat(await one(c,'SELECT id FROM offers WHERE id=$1 AND branch_id=$2',[offer,branch.id]),409,'offer_conflict');
    const version = await one(c,`INSERT INTO offer_versions
      (offer_id,category,description,terms,restrictions,image,percent,minimum,maximum_discount,starts_at,ends_at,total_limit,client_limit)
      VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13) RETURNING id,status`,[offer,b.category,text(b.description),text(b.terms,2000),
      text(b.restrictions,2000),b.image,integer(b.percent,1,100),integer(b.minimum,0,100000000),
      limit(b.maximumDiscount),startsAt,endsAt,limit(b.totalLimit),limit(b.clientLimit)]);
    await audit(c,req.user,'offer.created',version.id);
    return version;
  });
  res.status(201).json(row);
});

management.post('/partner/offer-versions/:id/submit', owner, async (req,res) => {
  await transaction(async c => {
    const version = await one(c,`SELECT v.id,o.branch_id FROM offer_versions v JOIN offers o ON o.id=v.offer_id
      WHERE v.id::text=$1 FOR UPDATE OF v`,[req.params.id]);
    requireThat(version,404,'offer_not_found');
    await branchAccess(c,req.user,version.branch_id);
    const row = await one(c,"UPDATE offer_versions SET status='review' WHERE id=$1 AND status='draft' RETURNING id",[version.id]);
    requireThat(row,409,'invalid_transition');
    await audit(c,req.user,'offer.submitted',version.id);
  });
  res.sendStatus(204);
});

management.get('/admin/offer-versions', admin, async (_req,res) => {
  res.json((await db.query("SELECT * FROM offer_versions WHERE status='review' ORDER BY id")).rows);
});

management.post('/admin/offer-versions/:id/moderate', admin, async (req,res) => {
  const {status,reason} = req.body ?? {};
  requireThat(['published','draft','paused'].includes(status),400,'invalid_status');
  await transaction(async c => {
    const offer = await one(c,`SELECT o.id FROM offers o JOIN offer_versions v ON v.offer_id=o.id
      WHERE v.id::text=$1 FOR UPDATE OF o`,[req.params.id]);
    requireThat(offer,404,'offer_not_found');
    const version = await one(c,'SELECT id,status FROM offer_versions WHERE id::text=$1 FOR UPDATE',[req.params.id]);
    requireThat(version.status === (status === 'paused' ? 'published' : 'review'),409,'invalid_transition');
    if (status === 'published') await c.query("UPDATE offer_versions SET status='paused' WHERE offer_id=$1 AND status='published'",[offer.id]);
    await c.query('UPDATE offer_versions SET status=$2 WHERE id=$1',[version.id,status]);
    if (status === 'paused') await c.query("UPDATE challenges SET status='cancelled' WHERE version_id=$1 AND status IN ('issued','reserved')",[version.id]);
    await audit(c,req.user,'offer.' + status,version.id,text(reason));
  });
  res.sendStatus(204);
});

management.get('/partner/branches/:branch/reports', owner, async (req,res) => {
  const branch = await branchAccess(db,req.user,req.params.branch);
  const after = req.query.from ?? '1970-01-01';
  const before = req.query.to ?? '9999-12-31';
  const validDate = value => typeof value === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(value) && !Number.isNaN(Date.parse(value));
  requireThat(validDate(after) && validDate(before) && after < before,400,'invalid_period');
  const report = await one(db,`SELECT count(*) FILTER (WHERE status='confirmed')::int AS confirmed,
    count(*) FILTER (WHERE status='reversed')::int AS reversed,
    coalesce(sum(discount) FILTER (WHERE status='confirmed'),0)::text AS savings
    FROM challenges WHERE branch_id=$1 AND (NOT $4::boolean OR commercial) AND confirmed_at >= $2::date AND confirmed_at < $3::date`,[branch.id,after,before,process.env.NODE_ENV === 'production']);
  if (req.query.format === 'csv') {
    res.attachment('redemptions.csv').type('text/csv')
      .send(`confirmed,reversed,savings\n${report.confirmed},${report.reversed},${report.savings}\n`);
  } else {
    res.json(report);
  }
});

management.post('/partner/branches/:branch/campaigns', owner, async (req,res) => {
  const row = await transaction(async c => {
    const branch = await branchAccess(c,req.user,req.params.branch);
    const campaign = await one(c,'INSERT INTO campaigns (branch_id,title) VALUES ($1,$2) RETURNING id,status',
      [branch.id,text(req.body?.title)]);
    await audit(c,req.user,'campaign.requested',campaign.id);
    return campaign;
  });
  res.status(201).json(row);
});

management.get('/partner/branches/:branch/campaigns', owner, async (req,res) => {
  const branch = await branchAccess(db,req.user,req.params.branch);
  res.json((await db.query('SELECT id,branch_id,title,status,created_at,fee,offer_id,starts_at,ends_at,position,(banner IS NOT NULL) AS has_banner FROM campaigns WHERE branch_id=$1 ORDER BY id DESC',[branch.id])).rows);
});

management.get('/admin/campaigns', admin, async (_req,res) => {
  res.json((await db.query('SELECT id,branch_id,title,status,created_at,fee,offer_id,starts_at,ends_at,position,(banner IS NOT NULL) AS has_banner FROM campaigns ORDER BY id DESC LIMIT 100')).rows);
});

management.patch('/admin/campaigns/:id', admin, async (req,res) => {
  const previous = {approved:['requested'],rejected:['requested'],active:['approved','paused'],paused:['active'],closed:['active','paused']};
  const status = req.body?.status;
  requireThat(Object.hasOwn(previous,status),400,'invalid_status');
  await transaction(async c => {
    const row = await one(c,`UPDATE campaigns SET status=$2 WHERE id::text=$1 AND status=ANY($3::text[]) AND ($2<>'active' OR fee=0 OR (banner IS NOT NULL
      AND EXISTS (SELECT 1 FROM subscription_payments p WHERE p.campaign_id=campaigns.id AND p.state='paid'))) RETURNING id`,
      [req.params.id,status,previous[status]]);
    requireThat(row,409,'invalid_transition');
    await audit(c,req.user,'campaign.' + status,row.id,text(req.body.reason));
  });
  res.sendStatus(204);
});

management.get('/admin/support', admin, async (_req,res) => {
  res.json((await db.query('SELECT id,message,closed,created_at FROM support_cases ORDER BY id DESC LIMIT 100')).rows);
});

management.patch('/admin/support/:id/close', admin, async (req,res) => {
  await transaction(async c => {
    const row = await one(c,'UPDATE support_cases SET closed=true WHERE id::text=$1 AND NOT closed RETURNING id',[req.params.id]);
    requireThat(row,404,'case_not_found');
    await audit(c,req.user,'support.closed',row.id);
  });
  res.sendStatus(204);
});

management.get('/admin/audit', admin, async (_req,res) => {
  res.json((await db.query('SELECT * FROM audit ORDER BY id DESC LIMIT 100')).rows);
});
