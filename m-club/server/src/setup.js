import { readFile } from 'node:fs/promises';
import { identifier, passwordHash } from './auth.js';
import { db, transaction } from './db.js';

try {
  const mode = process.argv[2];
  if (!['schema', 'demo', 'admin'].includes(mode)) throw new Error('Expected schema, demo or admin');
  if (mode === 'admin') {
    const email = process.env.MCLUB_ADMIN_EMAIL?.trim().toLowerCase();
    const password = process.env.MCLUB_ADMIN_PASSWORD;
    if (!email || !password || password.length < 12) throw new Error('Set admin email and a password of at least 12 characters');
    await db.query('INSERT INTO accounts (id,email,password_hash,role) VALUES ($1,$2,$3,$4)',
      [identifier(),email,await passwordHash(password),'admin']);
  } else {
    const sql = await readFile(new URL('../sql/' + mode + '.sql', import.meta.url), 'utf8');
    await transaction(connection => connection.query(sql));
  }
} finally {
  await db.end();
}
