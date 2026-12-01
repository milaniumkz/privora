import express, {Router} from 'express';
import { auth, identifier } from './auth.js';
import { db, transaction } from './db.js';
import { integer, one, requireThat, text } from './http.js';
import { isoDate } from './brand-access.js';
import { lockLoyalty } from './discounts.js';
import { audit, branchAccess } from './management.js';

export const shop = Router();
const client = auth('client');
const proprietor = auth('owner','admin');
const participant = auth('client','owner','admin');
const itemFields = 'id,branch_id AS "branchId",kind,title,description,price,active,booking_minutes AS "bookingMinutes"';
const orderFields = `id,title,kind,branch_id AS "branchId",price,bank,phone,status,
  created_at AS "createdAt",updated_at AS "updatedAt",
  party_size AS "partySize",booking_at AS "bookingAt",booking_minutes AS "bookingMinutes",booking_confirmed AS "bookingConfirmed",reschedule_at AS "rescheduleAt"`;
const isBuyer = user => user.role === 'client';

async function visibleBranch(c, id) {
  requireThat(await one(c,`SELECT b.id FROM branches b JOIN organizations o ON o.id=b.organization_id
    WHERE b.id=$1 AND b.active AND o.active`,[id]),404,'branch_not_found');
}

async function authorizedOrder(c, user, id, lock = false) {
  const order = await one(c,`SELECT * FROM shop_orders o WHERE o.id::text=$1 AND
    (CASE WHEN $2='client' THEN o.account_id=$3 ELSE $2='admin' OR EXISTS
      (SELECT 1 FROM memberships WHERE account_id=$3 AND branch_id=o.branch_id) END)
    ${lock ? 'FOR UPDATE' : ''}`,[id,user.role,user.id]);
  requireThat(order,404,'order_not_found');
  return order;
}

function orderView(row) {
  return {id:row.id,title:row.title,kind:row.kind,branchId:row.branch_id,price:row.price,
    bank:row.bank,phone:row.phone,status:row.status,createdAt:row.created_at,updatedAt:row.updated_at,
    partySize:row.party_size,bookingAt:row.booking_at,bookingMinutes:row.booking_minutes,bookingConfirmed:row.booking_confirmed,rescheduleAt:row.reschedule_at};
}

shop.get('/shop/branches/:branch/items', async (req,res) => {
  const {branch} = req.params;
  await visibleBranch(db,branch);
  res.json((await db.query(`SELECT ${itemFields} FROM shop_items WHERE branch_id=$1 AND active
    ORDER BY created_at DESC LIMIT 200`,[branch])).rows);
});

shop.get('/partner/branches/:branch/shop/items', proprietor, async (req,res) => {
  const branch = await branchAccess(db,req.user,req.params.branch);
  res.json((await db.query(`SELECT ${itemFields} FROM shop_items WHERE branch_id=$1
    ORDER BY created_at DESC LIMIT 200`,[branch.id])).rows);
});

async function saveItem(req,res) {
  const body = req.body ?? {};
  const branch = await branchAccess(db,req.user,req.params.branch);
  const kind = body.kind;
  requireThat(['product','service'].includes(kind) && typeof body.active === 'boolean',400,'invalid_shop_item');
  const booking = body.bookingMinutes == null ? null : integer(body.bookingMinutes,15,480);
  requireThat(booking == null || kind === 'service',400,'invalid_booking');
  const fields = [text(body.title,120),text(body.description,1500),integer(body.price,booking == null ? 1 : 0,1000000),
    kind,body.active,booking];
  const id = req.params.id ?? identifier();
  const saved = await transaction(async c => {
    const row = req.params.id
      ? await one(c,`UPDATE shop_items SET title=$3,description=$4,price=$5,kind=$6,active=$7,booking_minutes=$8
        WHERE id::text=$1 AND branch_id=$2 RETURNING ${itemFields}`,[id,branch.id,...fields])
      : await one(c,`INSERT INTO shop_items (id,branch_id,title,description,price,kind,active,booking_minutes)
        VALUES ($1,$2,$3,$4,$5,$6,$7,$8) RETURNING ${itemFields}`,[id,branch.id,...fields]);
    requireThat(row,404,'shop_item_not_found');
    await audit(c,req.user,'shop.item_saved',row.id);
    return row;
  });
  res.status(req.params.id ? 200 : 201).json(saved);
}
shop.post('/partner/branches/:branch/shop/items',proprietor,saveItem);
shop.put('/partner/branches/:branch/shop/items/:id',proprietor,saveItem);

shop.get('/shop/branches/:branch/reviews',async (req,res) => {
  const {branch} = req.params;
  await visibleBranch(db,branch);
  res.json((await db.query(`SELECT id,rating,body,updated_at AS "updatedAt" FROM shop_reviews
    WHERE branch_id=$1 AND NOT hidden ORDER BY updated_at DESC LIMIT 100`,[branch])).rows);
});
shop.put('/shop/branches/:branch/review',client,async (req,res) => {
  const {branch} = req.params;
  const rating = integer(req.body?.rating,1,5);
  const body = text(req.body?.body,1000);
  await transaction(async c => {
    await visibleBranch(c,branch);
    requireThat(await one(c,'SELECT id FROM accounts WHERE id=$1 AND active FOR UPDATE',[req.user.id]),401,'invalid_session');
    await c.query(`INSERT INTO shop_reviews (id,branch_id,account_id,rating,body) VALUES ($1,$2,$3,$4,$5)
      ON CONFLICT (branch_id,account_id) DO UPDATE SET rating=EXCLUDED.rating,body=EXCLUDED.body,updated_at=now()`,
    [identifier(),branch,req.user.id,rating,body]);
  });
  res.sendStatus(204);
});
shop.get('/admin/shop/reviews',auth('admin'),async (_req,res) => {
  res.json((await db.query(`SELECT id,branch_id AS "branchId",rating,body,hidden,
    updated_at AS "updatedAt" FROM shop_reviews ORDER BY updated_at DESC LIMIT 100`)).rows);
});
shop.patch('/admin/shop/reviews/:id',auth('admin'),async (req,res) => {
  const hidden = req.body?.hidden;
  requireThat(typeof hidden === 'boolean',400,'invalid_status');
  await transaction(async c => {
    const review = await one(c,'UPDATE shop_reviews SET hidden=$2 WHERE id::text=$1 RETURNING id',[req.params.id,hidden]);
    requireThat(review,404,'review_not_found');
    await audit(c,req.user,'shop.review_visibility',review.id);
  });
  res.sendStatus(204);
});

shop.post('/me/shop/orders',client,async (req,res) => {
  const {id,itemId,bank = null,phone,price,bookingAt = null,partySize = 1} = req.body ?? {};
  requireThat(typeof id === 'string' && /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(id),400,'invalid_order_id');
  requireThat(bank === null || ['kaspi','halyk'].includes(bank),400,'invalid_bank');
  const appointment = bookingAt == null ? null : new Date(typeof bookingAt === 'string' &&
    /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,3})?Z$/.test(bookingAt) ? bookingAt : NaN);
  requireThat(appointment == null || Number.isFinite(appointment.valueOf()),400,'invalid_booking');
  requireThat(typeof phone === 'string' && /^\+[1-9][0-9]{7,14}$/.test(phone),400,'invalid_phone');
  const expectedPrice = integer(price,0,1000000);
  integer(partySize,1,50);
  const order = await transaction(async c => {
    requireThat(await one(c,'SELECT id FROM accounts WHERE id=$1 AND active FOR UPDATE',[req.user.id]),401,'invalid_session');
    const existing = await one(c,'SELECT * FROM shop_orders WHERE id=$1 AND account_id=$2',[id,req.user.id]);
    if (existing) {
      requireThat(existing.item_id === itemId && existing.bank === bank && existing.phone === phone &&
        existing.price === expectedPrice && existing.party_size === partySize && existing.booking_at?.valueOf() === appointment?.valueOf(),409,'order_request_changed');
      return existing;
    }
    const item = await one(c,`SELECT i.* FROM shop_items i JOIN branches b ON b.id=i.branch_id
      JOIN organizations o ON o.id=b.organization_id WHERE i.id::text=$1 AND i.active AND b.active AND o.active
      FOR SHARE OF i,b,o`,[itemId]);
    requireThat(item,404,'shop_item_not_found');
    requireThat(item.price === expectedPrice,409,'shop_price_changed');
    requireThat((item.price>0) === (bank !== null),400,'invalid_bank');
    requireThat((item.booking_minutes !== null) === (appointment !== null),409,'booking_required');
    if (appointment) {
      requireThat(await one(c,`SELECT 1 WHERE $1::timestamptz>now()
        AND $1::timestamptz<now()+interval '90 days'`,[appointment]),409,'invalid_booking');
    }
    requireThat(!await one(c,`SELECT 1 FROM shop_orders WHERE account_id=$1
      AND created_at>now()-interval '1 minute' OFFSET 9 LIMIT 1`,[req.user.id]),429,'too_many_requests');
    const meeting = await one(c,`SELECT m.id,m.organizer,m.booking_id,x.item_id,x.starts_at
      FROM social_meetings m LEFT JOIN meeting_options x ON x.id=m.winning_option
      WHERE m.id=$1 FOR UPDATE OF m`,[id]);
    if (meeting) {
      requireThat(meeting.organizer===req.user.id && !meeting.booking_id && meeting.item_id===item.id
        && meeting.starts_at?.valueOf()===appointment?.valueOf(),409,'invalid_meeting_booking');
    }
    const attribution = appointment ? await one(c,`SELECT v.id FROM feed_ad_views v
      JOIN feed_promotions p ON p.id=v.promotion_id WHERE v.account_id=$1 AND p.branch_id=$2
      AND v.clicked_at>=now()-interval '7 days' ORDER BY v.clicked_at DESC LIMIT 1`,[req.user.id,item.branch_id]) : null;
    const created = await one(c,`INSERT INTO shop_orders (id,account_id,item_id,title,kind,branch_id,price,bank,phone,booking_at,booking_minutes,ad_view_id,party_size)
      VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9, $10,$11,$12,$13) RETURNING *`,
    [id,req.user.id,item.id,item.title,item.kind,item.branch_id,item.price,bank,phone,appointment,item.booking_minutes,attribution?.id ?? null,partySize]);
    if (meeting) await c.query('UPDATE social_meetings SET booking_id=$2 WHERE id=$1',[meeting.id,created.id]);
    if (process.env.MCLUB_SMTP_HOST && process.env.MCLUB_STAFF_LOGIN_DISABLED !== '1') {
      await c.query(`INSERT INTO shop_order_notifications (order_id,account_id)
        SELECT $1,a.id FROM accounts a JOIN memberships m ON m.account_id=a.id
        WHERE m.branch_id=$2 AND a.role='owner' AND a.active AND a.email_verified_at IS NOT NULL
        ON CONFLICT DO NOTHING`,[created.id,item.branch_id]);
    }
    return created;
  });
  res.status(201).json(orderView(order));
});

shop.get('/me/shop/orders',client,async (req,res) => {
  res.json((await db.query(`SELECT ${orderFields},buyer_unread AS unread FROM shop_orders
    WHERE account_id=$1 ORDER BY updated_at DESC LIMIT 100`,[req.user.id])).rows);
});
shop.get('/partner/shop/orders',proprietor,async (req,res) => {
  res.json((await db.query(`SELECT ${orderFields},seller_unread AS unread FROM shop_orders o
    WHERE ($1='admin' OR EXISTS (SELECT 1 FROM memberships WHERE account_id=$2 AND branch_id=o.branch_id))
    ORDER BY updated_at DESC LIMIT 100`,[req.user.role,req.user.id])).rows);
});
shop.get('/shop/orders/:id',participant,async (req,res) => {
  res.json(orderView(await authorizedOrder(db,req.user,req.params.id)));
});

shop.get('/shop/orders/:id/messages',participant,async (req,res) => {
  const data = await transaction(async c => {
    const o = await authorizedOrder(c,req.user,req.params.id,true);
    const unread = isBuyer(req.user) ? 'buyer_unread' : 'seller_unread';
    if (o[unread]) await c.query(`UPDATE shop_orders SET ${unread}=false WHERE id=$1`,[o.id]);
    const {rows} = await c.query(`SELECT id::text,sender,kind,body,created_at AS "createdAt" FROM (
      SELECT * FROM shop_messages WHERE order_id=$1 ORDER BY id DESC LIMIT 100
      ) latest ORDER BY latest.id`,[o.id]);
    return {order:orderView(o),messages:rows};
  });
  res.json(data);
});

async function addMessage(req,{kind,body = null,image = null,imageType = null}) {
  const buyer = isBuyer(req.user);
  await transaction(async c => {
    const o = await authorizedOrder(c,req.user,req.params.id,true);
    requireThat(!['completed','cancelled'].includes(o.status),409,'order_closed');
    if (kind !== 'text') {
      requireThat(!buyer && o.price>0 && (!o.booking_at || o.booking_confirmed) && ['requested','sent'].includes(o.status),409,'invoice_not_editable');
    }
    requireThat(!await one(c,`SELECT 1 FROM shop_messages WHERE order_id=$1 AND sender=$2
      AND created_at>now()-interval '1 minute' OFFSET 29 LIMIT 1`,[o.id,buyer ? 'buyer' : 'seller']),429,'too_many_requests');
    await c.query(`INSERT INTO shop_messages (order_id,sender,kind,body,image,image_type) VALUES ($1,$2,$3,$4,$5,$6)`,
      [o.id,buyer ? 'buyer' : 'seller',kind,body,image,imageType]);
    const unread = buyer ? 'seller_unread' : 'buyer_unread';
    await c.query(`UPDATE shop_orders SET ${unread}=true,updated_at=now(),
      status=CASE WHEN $2='text' THEN status ELSE 'sent' END WHERE id=$1`,[o.id,kind]);
  });
}
shop.post('/shop/orders/:id/messages',participant,async (req,res) => {
  const {kind} = req.body ?? {};
  const body = text(req.body?.body,2000);
  requireThat(['text','link'].includes(kind),400,'invalid_message');
  if (kind === 'link') {
    requireThat(!isBuyer(req.user),403,'forbidden');
    const link = URL.parse(body);
    requireThat(link?.protocol === 'https:' && !link.username && !link.password && Boolean(link.hostname),400,'invalid_payment_link');
  }
  await addMessage(req,{kind,body});
  res.sendStatus(204);
});

const pngSignature = Buffer.from([137,80,78,71,13,10,26,10]);
shop.post('/shop/orders/:id/qr',proprietor,express.raw({type:['image/png','image/jpeg'],limit:'512kb'}),
  async (req,res) => {
    const image = req.body;
    const imageType = req.is('image/png') ? 'image/png' : req.is('image/jpeg') ? 'image/jpeg' : null;
    requireThat(Buffer.isBuffer(image) && (imageType === 'image/png' ? image.subarray(0,8).equals(pngSignature)
      : imageType === 'image/jpeg' && image[0] === 255 && image[1] === 216 && image[2] === 255),400,'invalid_qr_image');
    await addMessage(req,{kind:'qr',image,imageType});
    res.sendStatus(204);
  });
shop.get('/shop/orders/:id/messages/:message/qr',participant,async (req,res) => {
  const o = await authorizedOrder(db,req.user,req.params.id);
  const image = await one(db,`SELECT image,image_type FROM shop_messages
    WHERE id::text=$1 AND order_id=$2 AND kind='qr'`,[req.params.message,o.id]);
  requireThat(image,404,'message_not_found');
  res.type(image.image_type).send(image.image);
});

shop.patch('/shop/orders/:id/status',participant,async (req,res) => {
  const target = req.body?.status;
  const buyer = isBuyer(req.user);
  const row = await transaction(async c => {
    const o = await authorizedOrder(c,req.user,req.params.id,true);
    if (target === o.status) return o;
    const canCancel = (buyer ? ['requested','confirmed'].includes(o.status)
      : ['requested','confirmed','sent'].includes(o.status)) && target === 'cancelled';
    const canProcess = !buyer && ((o.price>0 && (!o.booking_at || o.booking_confirmed) &&
      ['requested','sent'].includes(o.status) && target === 'paid') ||
      (['confirmed','paid'].includes(o.status) && target === 'completed'));
    requireThat(canCancel || canProcess,409,'invalid_order_transition');
    if (target==='paid' || target==='completed') await lockLoyalty(c,o.account_id);
    if (target==='completed' && o.booking_at) {
      requireThat(await one(c,'SELECT 1 WHERE $1::timestamptz<=now()',[o.booking_at]),409,'visit_not_yet_due');
    }
    const unread = buyer ? 'seller_unread' : 'buyer_unread';
    const changed = await one(c,`UPDATE shop_orders SET status=$2,${unread}=true,updated_at=now(),
      completed_at=CASE WHEN $2='completed' THEN now() ELSE completed_at END
      WHERE id=$1 RETURNING *`,[o.id,target]);
    await audit(c,req.user,'shop.order_status',o.id,target);
    return changed;
  });
  res.json(orderView(row));
});

async function requireFreeSlot(c,order,starts) {
  await c.query('SELECT id FROM shop_items WHERE id=$1 FOR UPDATE',[order.item_id]);
  requireThat(await one(c,"SELECT 1 WHERE $1::timestamptz>now() AND $1::timestamptz<now()+interval '90 days'",[starts]),409,'invalid_booking');
  const conflict = await one(c,`SELECT id FROM shop_orders WHERE item_id=$1 AND id<>$2
    AND booking_confirmed AND status<>'cancelled'
    AND booking_at<$3::timestamptz+make_interval(mins=>$4)
    AND booking_at+make_interval(mins=>booking_minutes)>$3::timestamptz`,
  [order.item_id,order.id,starts,order.booking_minutes]);
  requireThat(!conflict,409,'booking_slot_taken');
}

shop.post('/shop/orders/:id/confirm-booking',proprietor,async (req,res) => {
  const row = await transaction(async c => {
    const o = await authorizedOrder(c,req.user,req.params.id,true);
    requireThat(o.booking_at && o.status !== 'cancelled',409,'invalid_booking');
    if (o.booking_confirmed) return o;
    requireThat(o.status === 'requested',409,'invalid_order_transition');
    await requireFreeSlot(c,o,o.booking_at);
    const confirmed = await one(c,`UPDATE shop_orders SET booking_confirmed=true,
      status=CASE WHEN price=0 THEN 'confirmed' ELSE status END, buyer_unread=true,updated_at=now()
      WHERE id=$1 RETURNING *`,[o.id]);
    await audit(c,req.user,'shop.booking_confirmed',o.id);
    return confirmed;
  });
  res.json(orderView(row));
});

shop.put('/shop/orders/:id/reschedule',client,async (req,res) => {
  const starts = isoDate(req.body?.startsAt);
  const result = await transaction(async c => {
    const o = await authorizedOrder(c,req.user,req.params.id,true);
    requireThat(o.booking_at && !['cancelled','completed'].includes(o.status),409,'invalid_booking');
    requireThat(await one(c,"SELECT 1 WHERE $1::timestamptz>now() AND $1::timestamptz<now()+interval '90 days'",[starts]),409,'invalid_booking');
    return one(c,`UPDATE shop_orders SET reschedule_at=$2,seller_unread=true,updated_at=now()
      WHERE id=$1 RETURNING *`,[o.id,starts]);
  });
  res.json(orderView(result));
});

shop.post('/shop/orders/:id/reschedule',proprietor,async (req,res) => {
  const {approve} = req.body ?? {};
  requireThat(typeof approve==='boolean',400,'invalid_input');
  const result = await transaction(async c => {
    const o = await authorizedOrder(c,req.user,req.params.id,true);
    requireThat(o.reschedule_at && !['cancelled','completed'].includes(o.status),409,'invalid_booking');
    if (approve) await requireFreeSlot(c,o,o.reschedule_at);
    const row = await one(c,`UPDATE shop_orders SET reschedule_at=NULL,buyer_unread=true,updated_at=now(),
      booking_at=CASE WHEN $2 THEN reschedule_at ELSE booking_at END,
      booking_confirmed=CASE WHEN $2 THEN true ELSE booking_confirmed END,
      status=CASE WHEN $2 AND price=0 THEN 'confirmed' ELSE status END
      WHERE id=$1 RETURNING *`,[o.id,approve]);
    await audit(c,req.user,approve?'shop.booking_rescheduled':'shop.reschedule_declined',o.id);
    return row;
  });
  res.json(orderView(result));
});
