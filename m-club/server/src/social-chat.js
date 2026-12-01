import { Router } from 'express';
import { auth, identifier } from './auth.js';
import { db, transaction } from './db.js';
import { integer, one, requireThat, text } from './http.js';
import { brandBranch, isoDate, publishedPost } from './brand-access.js';

export const socialChat = Router();
const client = auth('client');
const admin = auth('admin');

async function profile(c,id) {
  const handle = identifier().replaceAll('-','').slice(0,12);
  await c.query('INSERT INTO chat_settings (account_id,handle) VALUES ($1,$2) ON CONFLICT (account_id) DO NOTHING',[id,handle]);
  return one(c,'SELECT handle,display_name AS "displayName",allow_direct AS "allowDirect",allow_groups AS "allowGroups" FROM chat_settings WHERE account_id=$1',[id]);
}
async function member(c,id,account) {
  const row = await one(c,`SELECT ch.*,m.muted FROM social_chats ch JOIN social_chat_members m ON m.chat_id=ch.id
    WHERE ch.id::text=$1 AND m.account_id=$2`,[id,account]);
  requireThat(row,404,'chat_not_found');
  return row;
}
async function addGuests(c,chat,actor,codes,direct = false) {
  for (const code of codes) {
    const invited = await one(c,`SELECT s.account_id FROM chat_settings s JOIN accounts a ON a.id=s.account_id
      WHERE s.handle=$1 AND a.active AND a.role='client' AND a.id<>$2
      AND CASE WHEN $3 THEN s.allow_direct ELSE s.allow_groups END
      AND NOT EXISTS (SELECT 1 FROM chat_blocks WHERE (owner_id=$2 AND blocked_id=a.id) OR (owner_id=a.id AND blocked_id=$2))`,
    [code,actor,direct]);
    requireThat(invited,404,'invite_unavailable');
    if (!chat) return invited.account_id;
    await c.query('INSERT INTO social_chat_members (chat_id,account_id) VALUES ($1,$2) ON CONFLICT DO NOTHING',
      [chat,invited.account_id]);
  }
}
function handles(values) {
  requireThat(Array.isArray(values) && values.length<=15 && values.every(value=>typeof value==='string' && /^[a-f0-9]{12}$/.test(value)),400,'invalid_chat_handles');
  return [...new Set(values)];
}

socialChat.get('/me/chat-settings',client,async (req,res) => res.json(await profile(db,req.user.id)));
socialChat.put('/me/chat-settings',client,async (req,res) => {
  const {allowDirect,allowGroups} = req.body ?? {};
  requireThat(typeof allowDirect==='boolean' && typeof allowGroups==='boolean',400,'invalid_input');
  await profile(db,req.user.id);
  await db.query('UPDATE chat_settings SET display_name=$2,allow_direct=$3,allow_groups=$4 WHERE account_id=$1',
    [req.user.id,text(req.body.displayName,60),allowDirect,allowGroups]);
  res.sendStatus(204);
});
socialChat.get('/me/chats',client,async (req,res) => {
  await profile(db,req.user.id);
  res.json((await db.query(`SELECT c.id,
    CASE WHEN c.direct_key IS NULL THEN c.title ELSE coalesce((SELECT s.display_name FROM social_chat_members x
      LEFT JOIN chat_settings s ON s.account_id=x.account_id WHERE x.chat_id=c.id AND x.account_id<>$1 LIMIT 1),'Диалог') END AS title,
    (c.direct_key IS NOT NULL) AS direct,m.muted,coalesce(latest.at,c.created_at) AS "updatedAt",
    (SELECT count(*)::int FROM social_messages s WHERE s.chat_id=c.id AND s.account_id<>$1 AND s.created_at>m.read_at
      AND NOT EXISTS (SELECT 1 FROM chat_blocks b WHERE b.owner_id=$1 AND b.blocked_id=s.account_id)) AS unread
    FROM social_chat_members m JOIN social_chats c ON c.id=m.chat_id
    LEFT JOIN LATERAL (SELECT max(created_at) AS at FROM social_messages WHERE chat_id=c.id) latest ON true
    WHERE m.account_id=$1 ORDER BY "updatedAt" DESC LIMIT 100`,[req.user.id])).rows);
});
socialChat.post('/me/chats',client,async (req,res) => {
  const codes = handles(req.body?.people ?? []);
  const direct = req.body?.direct===true;
  requireThat(!direct || codes.length===1,400,'invalid_chat');
  const chat = await transaction(async c => {
    await profile(c,req.user.id);
    const other = direct ? await addGuests(c,null,req.user.id,codes,true) : null;
    const key = direct ? [req.user.id,other].sort().join(':') : null;
    const id = identifier();
    const created = await one(c,`INSERT INTO social_chats (id,creator,title,direct_key) VALUES ($1,$2,$3,$4)
      ON CONFLICT (direct_key) DO UPDATE SET direct_key=EXCLUDED.direct_key RETURNING id,title`,
    [id,req.user.id,direct ? 'Диалог' : text(req.body?.title,120),key]);
    await c.query('INSERT INTO social_chat_members (chat_id,account_id) VALUES ($1,$2) ON CONFLICT DO NOTHING',
      [created.id,req.user.id]);
    await addGuests(c,created.id,req.user.id,codes,direct);
    return created;
  });
  res.status(201).json(chat);
});
socialChat.post('/me/chats/:id/members',client,async (req,res) => {
  await transaction(async c => {
    const chat = await member(c,req.params.id,req.user.id);
    requireThat(!chat.direct_key && chat.creator===req.user.id,403,'forbidden');
    await c.query('SELECT id FROM social_chats WHERE id=$1 FOR UPDATE',[chat.id]);
    const codes = handles(req.body?.people);
    const {count} = await one(c,'SELECT count(*)::int FROM social_chat_members WHERE chat_id=$1',[chat.id]);
    requireThat(count+codes.length<=50,409,'chat_full');
    await addGuests(c,chat.id,req.user.id,codes);
  });
  res.sendStatus(204);
});
socialChat.patch('/me/chats/:id',client,async (req,res) => {
  requireThat(typeof req.body?.muted==='boolean',400,'invalid_input');
  const chat = await member(db,req.params.id,req.user.id);
  await db.query('UPDATE social_chat_members SET muted=$3 WHERE chat_id=$1 AND account_id=$2',[chat.id,req.user.id,req.body.muted]);
  res.sendStatus(204);
});

socialChat.get('/me/chats/:id/messages',client,async (req,res) => {
  const chat = await member(db,req.params.id,req.user.id);
  const {rows} = await db.query(`SELECT * FROM (SELECT m.id,m.body,m.brand_id AS "brandId",m.post_id AS "postId",
    m.created_at AS "createdAt",m.account_id=$2 AS mine,s.handle,coalesce(s.display_name,'Участник') AS author,
    o.name AS brand,p.body AS "postBody" FROM social_messages m LEFT JOIN chat_settings s ON s.account_id=m.account_id
    LEFT JOIN organizations o ON o.id=m.brand_id AND o.active AND o.verified
    LEFT JOIN brand_posts p ON p.id=m.post_id AND o.id=p.organization_id AND ${publishedPost}
    WHERE m.chat_id=$1 AND NOT EXISTS (SELECT 1 FROM chat_blocks b WHERE b.owner_id=$2 AND b.blocked_id=m.account_id)
    ORDER BY m.created_at DESC LIMIT 100) latest ORDER BY "createdAt"`,[chat.id,req.user.id]);
  if (rows.length) await db.query('UPDATE social_chat_members SET read_at=greatest(read_at,$3) WHERE chat_id=$1 AND account_id=$2',
    [chat.id,req.user.id,rows.at(-1).createdAt]);
  const meetings = await db.query(`SELECT m.id,m.title,m.winning_option AS "winnerId",m.join_code AS "joinCode",
    m.organizer=$2 AS organizer,b.status AS "bookingStatus",b.booking_confirmed AS "bookingConfirmed"
    FROM social_meetings m LEFT JOIN shop_orders b ON b.id=m.booking_id WHERE m.chat_id=$1 ORDER BY m.created_at DESC LIMIT 30`,
  [chat.id,req.user.id]);
  res.json({messages:rows,meetings:meetings.rows,muted:chat.muted,direct:chat.direct_key!==null});
});

socialChat.post('/me/chats/:id/messages',client,async (req,res) => {
  const chat = await member(db,req.params.id,req.user.id);
  const {brandId,postId} = req.body ?? {};
  const body = req.body?.body == null ? null : text(req.body.body,2000);
  requireThat(body || brandId,400,'empty_message');
  if (chat.direct_key) requireThat(!await one(db,`SELECT 1 FROM social_chat_members m JOIN chat_blocks b ON
    (b.owner_id=m.account_id AND b.blocked_id=$2) OR (b.blocked_id=m.account_id AND b.owner_id=$2)
    WHERE m.chat_id=$1`,[chat.id,req.user.id]),403,'chat_blocked');
  if (brandId) requireThat(await one(db,'SELECT id FROM organizations WHERE id=$1 AND active AND verified',[brandId]),404,'brand_not_found');
  if (postId) requireThat(brandId && await one(db,`SELECT p.id FROM brand_posts p JOIN organizations o ON o.id=p.organization_id
    WHERE p.id::text=$1 AND o.id=$2 AND ${publishedPost}`,[postId,brandId]),404,'post_not_found');
  requireThat(!await one(db,`SELECT 1 FROM social_messages WHERE account_id=$1 AND created_at>now()-interval '1 minute'
    OFFSET 29 LIMIT 1`,[req.user.id]),429,'too_many_requests');
  await db.query('INSERT INTO social_messages (id,chat_id,account_id,body,brand_id,post_id) VALUES ($1,$2,$3,$4,$5,$6)',
    [identifier(),chat.id,req.user.id,body,brandId ?? null,postId ?? null]);
  res.sendStatus(204);
});

socialChat.put('/me/chat-blocks/:handle',client,async (req,res) => {
  const account = await one(db,'SELECT account_id FROM chat_settings WHERE handle=$1 AND account_id<>$2',[req.params.handle,req.user.id]);
  requireThat(account,404,'participant_not_found');
  requireThat(typeof req.body?.blocked==='boolean',400,'invalid_input');
  if (req.body.blocked) await db.query('INSERT INTO chat_blocks VALUES ($1,$2) ON CONFLICT DO NOTHING',[req.user.id,account.account_id]);
  else await db.query('DELETE FROM chat_blocks WHERE owner_id=$1 AND blocked_id=$2',[req.user.id,account.account_id]);
  res.sendStatus(204);
});
socialChat.put('/me/chats/:id/report/:message',client,async (req,res) => {
  const chat = await member(db,req.params.id,req.user.id);
  const row = await one(db,`INSERT INTO chat_reports (message_id,account_id,reason)
    SELECT id,$3,$4 FROM social_messages WHERE id::text=$1 AND chat_id=$2 AND account_id<>$3
    ON CONFLICT (message_id,account_id) DO UPDATE SET reason=EXCLUDED.reason RETURNING message_id`,
  [req.params.message,chat.id,req.user.id,text(req.body?.reason,500)]);
  requireThat(row,404,'message_not_found');
  res.sendStatus(204);
});
socialChat.get('/admin/chat-reports',admin,async (_req,res) => {
  res.json((await db.query(`SELECT p.message_id,p.reason,p.created_at,m.body FROM chat_reports p
    JOIN social_messages m ON m.id=p.message_id ORDER BY p.created_at DESC LIMIT 100`)).rows);
});

async function meeting(c,id,account,lock = false) {
  const row = await one(c,`SELECT m.* FROM social_meetings m JOIN social_chat_members s ON s.chat_id=m.chat_id
    WHERE m.id::text=$1 AND s.account_id=$2 ${lock ? 'FOR UPDATE OF m' : ''}`,[id,account]);
  requireThat(row,404,'meeting_not_found');
  return row;
}

socialChat.post('/me/chats/:id/meetings',client,async (req,res) => {
  const {title,options} = req.body ?? {};
  requireThat(Array.isArray(options) && options.length>=1 && options.length<=8,400,'invalid_meeting_options');
  const id = identifier();
  await transaction(async c => {
    const chat = await member(c,req.params.id,req.user.id);
    requireThat(chat.direct_key===null,409,'group_required');
    await c.query('INSERT INTO social_meetings (id,chat_id,organizer,title,join_code) VALUES ($1,$2,$3,$4,$5)',
      [id,chat.id,req.user.id,text(title,120),identifier()]);
    for (const option of options) {
      const starts = isoDate(option?.startsAt);
      requireThat(starts>Date.now() && starts-Date.now()<90*86400000,400,'invalid_date');
      const branch = await one(c,`SELECT b.id FROM branches b JOIN organizations o ON o.id=b.organization_id
        WHERE b.id=$1 AND b.active AND o.active AND o.verified`,[option?.branchId]);
      requireThat(branch,404,'branch_not_found');
      if (option.itemId) requireThat(await one(c,'SELECT id FROM shop_items WHERE id::text=$1 AND branch_id=$2 AND active AND booking_minutes IS NOT NULL',
        [option.itemId,branch.id]),400,'booking_item_required');
      await c.query('INSERT INTO meeting_options VALUES ($1,$2,$3,$4,$5)',
        [identifier(),id,branch.id,option.itemId ?? null,starts]);
    }
  });
  res.status(201).json({id});
});
socialChat.get('/me/meetings/:id',client,async (req,res) => {
  const m = await meeting(db,req.params.id,req.user.id);
  const {rows} = await db.query(`SELECT x.id,x.starts_at AS "startsAt",b.id AS "branchId",p.id AS "brandId",p.name AS brand,
    p.cover_id AS "coverId",p.description,p.club_terms AS "clubTerms",b.address,
    i.id AS "itemId",i.title,i.price,i.booking_minutes AS "bookingMinutes",
    (SELECT count(*)::int FROM meeting_votes WHERE option_id=x.id) AS votes
    FROM meeting_options x JOIN branches b ON b.id=x.branch_id JOIN organizations p ON p.id=b.organization_id
    LEFT JOIN shop_items i ON i.id=x.item_id AND i.active WHERE x.meeting_id=$1 ORDER BY x.starts_at`,[m.id]);
  const vote = await one(db,'SELECT option_id AS "optionId",rsvp FROM meeting_votes WHERE meeting_id=$1 AND account_id=$2',[m.id,req.user.id]);
  const going = await one(db,"SELECT count(*)::int AS count FROM meeting_votes WHERE meeting_id=$1 AND rsvp='going'",[m.id]);
  const order = m.booking_id ? await one(db,'SELECT status,booking_confirmed AS confirmed,booking_at AS "bookingAt",reschedule_at AS "rescheduleAt" FROM shop_orders WHERE id=$1',[m.booking_id]) : null;
  res.json({id:m.id,title:m.title,winnerId:m.winning_option,organizer:m.organizer===req.user.id,joinCode:m.join_code,
    options:rows,vote,going:going.count,booking:order});
});
socialChat.put('/me/meetings/:id/vote',client,async (req,res) => {
  const {optionId,rsvp} = req.body ?? {};
  requireThat(['going','maybe','no'].includes(rsvp),400,'invalid_rsvp');
  await transaction(async c => {
    const m = await meeting(c,req.params.id,req.user.id,true);
    const option = optionId == null ? null : await one(c,'SELECT id FROM meeting_options WHERE meeting_id=$1 AND id::text=$2',[m.id,optionId]);
    requireThat(option || optionId == null,400,'invalid_meeting_option');
    const existing = await one(c,'SELECT option_id FROM meeting_votes WHERE meeting_id=$1 AND account_id=$2',[m.id,req.user.id]);
    requireThat(!m.winning_option || optionId == null || existing?.option_id===optionId,409,'meeting_voting_closed');
    await c.query(`INSERT INTO meeting_votes VALUES ($1,$2,$3,$4) ON CONFLICT (meeting_id,account_id) DO UPDATE
      SET option_id=EXCLUDED.option_id,rsvp=EXCLUDED.rsvp`,[m.id,req.user.id,m.winning_option ? existing?.option_id ?? null : option?.id ?? null,rsvp]);
  });
  res.sendStatus(204);
});
socialChat.patch('/me/meetings/:id',client,async (req,res) => {
  const b = req.body ?? {};
  await transaction(async c => {
    const m = await meeting(c,req.params.id,req.user.id,true);
    requireThat(m.organizer===req.user.id,403,'forbidden');
    if (b.winnerId) {
      const option = await one(c,`SELECT x.id,(SELECT count(*) FROM meeting_votes WHERE option_id=x.id) AS votes FROM meeting_options x
        WHERE x.id::text=$1 AND x.meeting_id=$2 AND x.starts_at>now()`,[b.winnerId,m.id]);
      const max = await one(c,'SELECT count(*) AS votes FROM meeting_votes WHERE meeting_id=$1 AND option_id IS NOT NULL GROUP BY option_id ORDER BY votes DESC LIMIT 1',[m.id]);
      requireThat(option && Number(option.votes)>=Number(max?.votes ?? 0) && (!m.winning_option || m.winning_option===b.winnerId),
        409,'invalid_meeting_option');
      await c.query('UPDATE social_meetings SET winning_option=$2 WHERE id=$1',[m.id,option.id]);
    }
    if (b.revoke===true) await c.query('UPDATE social_meetings SET join_code=NULL WHERE id=$1',[m.id]);
    if (b.bookingId) {
      const order = await one(c,`SELECT o.id FROM shop_orders o JOIN meeting_options x ON x.id=$2
        WHERE o.id::text=$1 AND o.account_id=$3 AND o.branch_id=x.branch_id AND o.item_id=x.item_id AND o.booking_at=x.starts_at`,
      [b.bookingId,m.winning_option,req.user.id]);
      requireThat(order && (!m.booking_id || m.booking_id===order.id),409,'invalid_meeting_booking');
      await c.query('UPDATE social_meetings SET booking_id=$2 WHERE id=$1',[m.id,order.id]);
    }
  });
  res.sendStatus(204);
});

socialChat.get('/meetings/invite/:code',async (req,res) => {
  const data = await one(db,`SELECT m.title,o.starts_at AS "startsAt",b.address,p.name AS brand,p.description,
    p.club_terms AS "clubTerms",p.cover_id AS "coverId"
    FROM social_meetings m JOIN LATERAL (SELECT * FROM meeting_options WHERE meeting_id=m.id
      ORDER BY (id=m.winning_option) DESC NULLS LAST,starts_at LIMIT 1) o ON true
    JOIN branches b ON b.id=o.branch_id JOIN organizations p ON p.id=b.organization_id
    WHERE m.join_code::text=$1 AND b.active AND p.active AND p.verified AND o.starts_at>now()`,[req.params.code]);
  requireThat(data,404,'meeting_not_found');
  res.json(data);
});
socialChat.post('/meetings/invite/:code/join',client,async (req,res) => {
  const result = await transaction(async c => {
    const m = await one(c,`SELECT m.* FROM social_meetings m WHERE m.join_code::text=$1 AND EXISTS
      (SELECT 1 FROM meeting_options x WHERE x.meeting_id=m.id AND x.starts_at>now()
        AND (m.winning_option IS NULL OR x.id=m.winning_option)) FOR UPDATE`,[req.params.code]);
    requireThat(m,404,'meeting_not_found');
    requireThat(!await one(c,`SELECT 1 FROM chat_blocks WHERE (owner_id=$1 AND blocked_id=$2)
      OR (owner_id=$2 AND blocked_id=$1)`,[m.organizer,req.user.id]),403,'chat_blocked');
    await c.query('SELECT id FROM social_chats WHERE id=$1 FOR UPDATE',[m.chat_id]);
    const {count} = await one(c,'SELECT count(*)::int AS count FROM social_chat_members WHERE chat_id=$1 AND account_id<>$2',
      [m.chat_id,req.user.id]);
    requireThat(count<50,409,'chat_full');
    await profile(c,req.user.id);
    await c.query('INSERT INTO social_chat_members (chat_id,account_id) VALUES ($1,$2) ON CONFLICT DO NOTHING',[m.chat_id,req.user.id]);
    return {id:m.id,chatId:m.chat_id};
  });
  res.json(result);
});
