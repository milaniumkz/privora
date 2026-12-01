import { readFile } from 'node:fs/promises';
import { identifier, passwordHash } from './auth.js';
import { db, transaction } from './db.js';

try {
  const mode = process.argv[2];
  if (!['schema', 'demo', 'admin', 'kaspi-pilot'].includes(mode)) throw new Error('Expected schema, demo, admin or kaspi-pilot');
  if (mode === 'admin') {
    const email = process.env.MCLUB_ADMIN_EMAIL?.trim().toLowerCase();
    const password = process.env.MCLUB_ADMIN_PASSWORD;
    if (!email || !password || password.length < 12) throw new Error('Set admin email and a password of at least 12 characters');
    await db.query('INSERT INTO accounts (id,email,password_hash,role) VALUES ($1,$2,$3,$4)',
      [identifier(),email,await passwordHash(password),'admin']);
  } else {
    if (mode === 'kaspi-pilot') {
      if (process.env.MCLUB_KASPI_PILOT !== '1') throw new Error('Use a separate pilot database and set MCLUB_KASPI_PILOT=1');
      const email = process.env.MCLUB_PILOT_CASHIER_EMAIL?.trim().toLowerCase();
      const password = process.env.MCLUB_PILOT_CASHIER_PASSWORD;
      if (!email || !password || password.length < 12) throw new Error('Set pilot cashier email and password');
      const sql = await readFile(new URL('../sql/kaspi-pilot.sql',import.meta.url),'utf8');
      const hash = await passwordHash(password);
      await transaction(async c => {
        await c.query(sql);
        await c.query("INSERT INTO accounts (id,email,password_hash,role) VALUES ($1,$2,$3,'cashier') ON CONFLICT (email) DO NOTHING",
          [identifier(),email,hash]);
        const {rows:[account]} = await c.query("SELECT id,role FROM accounts WHERE email=$1",[email]);
        if (account.role !== 'cashier') throw new Error('Pilot cashier email is in use by another role');
        await c.query(`INSERT INTO memberships (account_id,branch_id) SELECT $1,id FROM branches
          WHERE id IN ('forma-center','line-bostandyk') ON CONFLICT DO NOTHING`,[account.id]);
      });
    } else {
      const sql = await readFile(new URL('../sql/' + mode + '.sql', import.meta.url), 'utf8');
      await transaction(connection => connection.query(sql));
    }
  }
} finally {
  await db.end();
}
