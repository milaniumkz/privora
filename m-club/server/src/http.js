export class HttpError extends Error {
  constructor(status, code) {
    super(code);
    this.status = status;
  }
}

export function requireThat(condition, status, code) {
  if (!condition) throw new HttpError(status, code);
}

export function text(value, max = 200) {
  requireThat(typeof value === 'string' && value.trim().length > 0 && value.length <= max, 400, 'invalid_input');
  return value.trim();
}

export function slug(value) {
  const input = text(value, 64);
  requireThat(/^[a-z0-9]+(?:-[a-z0-9]+)*$/.test(input), 400, 'invalid_identifier');
  return input;
}

export function integer(value, min, max) {
  requireThat(Number.isInteger(value) && value >= min && value <= max, 400, 'invalid_number');
  return value;
}

export async function one(connection, sql, params) {
  return (await connection.query(sql, params)).rows[0];
}
