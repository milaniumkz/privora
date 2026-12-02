import { integer, requireThat } from './http.js';

export function priceReceipt(amount, offer) {
  const value = integer(amount, 1, 100_000_000);
  requireThat(value >= offer.minimum, 422, 'minimum_not_met');
  const discount = Math.min(Math.floor(value * offer.percent / 100), offer.maximum_discount ?? value);
  return { amount: value, discount, total: value - discount };
}

const targets = Object.freeze({ confirm: 'confirmed', cancel: 'cancelled', reverse: 'reversed' });

export function checkCashierAction(action, role) {
  requireThat(Object.hasOwn(targets, action), 404, 'action_not_found');
  requireThat(action === 'reverse' ? role === 'owner' || role === 'admin' : role === 'cashier', 403, 'forbidden');
}

export function nextReceiptStatus(action, status, expired) {
  const target = targets[action];
  if (status === target) return target;
  if (action === 'confirm') requireThat(!expired, 410, 'challenge_expired');
  const allowed = action === 'confirm' ? status === 'reserved'
    : action === 'cancel' ? status === 'issued' || status === 'reserved'
    : status === 'confirmed';
  requireThat(allowed, 409, 'invalid_transition');
  return target;
}

export function catalogBounds(value) {
  if (value === undefined) return [0, 0, 1, 1];
  const parts = typeof value === 'string' ? value.split(',') : [];
  const bounds = parts.map(Number);
  requireThat(bounds.length === 4 && parts.every(part => part.trim() !== '')
    && bounds.every(point => point >= 0 && point <= 1)
    && bounds[0] <= bounds[2] && bounds[1] <= bounds[3], 400, 'invalid_bbox');
  return bounds;
}
