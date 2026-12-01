import { Router } from 'express';
import { auth } from './auth.js';
import { db, transaction } from './db.js';
import { integer, one, requireThat, slug, text } from './http.js';
import { audit } from './management.js';

const defaults = Object.freeze({
  homeTitle:'Твои привилегии',
  homeSubtitle:'Открывай места. Экономь на любимом.',
  announcement:'',
  defaultCityId:null,
  featuredOfferId:null,
  showMembershipCard:false,
  checkoutEnabled:true,
});

export async function currentSettings(connection = db) {
  const row = await one(connection,'SELECT revision,config FROM app_settings ORDER BY revision DESC LIMIT 1');
  return {revision:row.revision,...defaults,...row.config};
}

async function saveSettings(connection, user, config, reason) {
  const next = await one(connection,'INSERT INTO app_settings (config) VALUES ($1) RETURNING revision',[config]);
  await audit(connection,user,'app_config.changed',next.revision,reason);
  return {revision:next.revision,...config};
}

const optionalText = (value,max) => {
  requireThat(typeof value === 'string' && value.length <= max,400,'invalid_app_setting');
  return value.trim();
};

export const settings = Router();
settings.get('/app-config', async (_req,res) => res.json(await currentSettings()));
settings.patch('/admin/app-config', auth('admin'), async (req,res) => {
  const body = req.body ?? {};
  const patch = body.patch;
  requireThat(patch && typeof patch === 'object' && !Array.isArray(patch),400,'invalid_settings_patch');
  const keys = Object.keys(patch);
  requireThat(keys.length && keys.every(key => Object.hasOwn(defaults,key)),400,'unknown_app_setting');
  const expected = integer(body.revision,0,2147483647);
  const reason = text(body.reason,300);
  const updated = await transaction(async c => {
    await c.query('SELECT pg_advisory_xact_lock(2,1)');
    const existing = await currentSettings(c);
    requireThat(existing.revision === expected,409,'settings_changed');
    const {revision: _revision,...config} = existing;
    for (const key of keys) {
      const value = patch[key];
      if (typeof defaults[key] === 'boolean') {
        requireThat(typeof value === 'boolean',400,'invalid_app_setting');
        config[key] = value;
      } else if (key === 'defaultCityId' || key === 'featuredOfferId') {
        const id = value === null ? null : slug(value);
        const lookup = key === 'defaultCityId' ? 'SELECT id FROM cities WHERE id=$1' : 'SELECT id FROM offers WHERE id=$1';
        if (id !== null) requireThat(await one(c,lookup,[id]),400,'unknown_app_reference');
        config[key] = id;
      } else {
        config[key] = key === 'announcement' ? optionalText(value,300) : text(value,120);
      }
    }
    return saveSettings(c,req.user,config,reason);
  });
  res.json(updated);
});

settings.get('/admin/app-config/history',auth('admin'),async (_req,res) => {
  const {rows} = await db.query('SELECT revision,changed_at AS "changedAt" FROM app_settings ORDER BY revision DESC LIMIT 20');
  res.json(rows);
});

settings.post('/admin/app-config/restore',auth('admin'),async (req,res) => {
  const expected = integer(req.body?.revision,0,2147483647);
  const target = integer(req.body?.target,0,2147483647);
  const reason = text(req.body?.reason,250);
  const restored = await transaction(async c => {
    await c.query('SELECT pg_advisory_xact_lock(2,1)');
    const current = await currentSettings(c);
    requireThat(current.revision === expected,409,'settings_changed');
    const previous = await one(c,'SELECT config FROM app_settings WHERE revision=$1',[target]);
    requireThat(previous,404,'unknown_app_revision');
    return saveSettings(c,req.user,{...defaults,...previous.config},'Restore ' + target + ': ' + reason);
  });
  res.json(restored);
});
