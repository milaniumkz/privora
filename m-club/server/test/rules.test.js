import assert from 'node:assert/strict';
import { test } from 'node:test';
import { catalogBounds, checkCashierAction, nextReceiptStatus, priceReceipt } from '../src/rules.js';

const fail = (run, status, code) => assert.throws(run, { status, message: code });
const offer = (percent, minimum, maximum_discount) => ({ percent, minimum, maximum_discount });

// A reproducible generator with independent sequences for each input family.
function generator(seed) {
  return ceiling => {
    seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
    return seed % ceiling;
  };
}

const prices = generator(19);
for (let index = 0; index < 5_000; index++) {
  const amount = index % 50 === 0 ? 100_000_000 : index % 23 === 0 ? 1 : prices(100_000_000) + 1;
  const percent = 1 + index % 100;
  const minimum = index % 4 === 0 && amount < 100_000_000 ? amount + 1 : prices(amount) + 1;
  const cap = index % 3 === 0 ? null : prices(amount) + 1;
  test(`receipt price #${index + 1}: amount=${amount}, percent=${percent}, minimum=${minimum}, cap=${cap}`, () => {
    const quote = () => priceReceipt(amount, offer(percent, minimum, cap));
    if (amount < minimum) return fail(quote, 422, 'minimum_not_met');
    const raw = BigInt(amount) * BigInt(percent) / 100n;
    const discount = Number(cap !== null && BigInt(cap) < raw ? BigInt(cap) : raw);
    assert.deepEqual(quote(), { amount, discount, total: amount - discount });
    assert(amount - discount >= 0);
    if (amount < 100_000_000) assert(priceReceipt(amount + 1, offer(percent, minimum, cap)).discount >= discount);
  });
}

const points = generator(71);
for (let index = 0; index < 4_650; index++) {
  const [x, y] = [points(10_001), points(10_001)];
  const [x2, y2] = [x + points(10_001 - x), y + points(10_001 - y)];
  const expected = [x, y, x2, y2].map(point => point / 10_000);
  const inputs = [
    expected.join(','), [x2 / 10_000, y / 10_000, (x2 - 1) / 10_000, y2 / 10_000].join(','),
    expected.slice(1).join(','), expected.join(',') + ',0', expected.slice(0, 3).join(',') + ', ',
    [-0.0001, ...expected.slice(1)].join(','), [...expected.slice(0, 3), 1.0001].join(','),
    [...expected.slice(0, 3), 'Infinity'].join(','), [expected.join(',')], { bbox: expected },
  ];
  const kind = index % inputs.length;
  test(`catalog bounds #${index + 1}: variant=${kind}, rectangle=${expected.join(',')}`, () => {
    if (kind === 0) assert.deepEqual(catalogBounds(inputs[kind]), expected);
    else fail(() => catalogBounds(inputs[kind]), 400, 'invalid_bbox');
    assert.deepEqual(catalogBounds(undefined), [0, 0, 1, 1]);
  });
}

const matrix = {
  confirm: { issued: 409, reserved: 'confirmed', confirmed: 'confirmed', cancelled: 409, reversed: 409, expired: 409 },
  cancel: { issued: 'cancelled', reserved: 'cancelled', confirmed: 409, cancelled: 'cancelled', reversed: 409, expired: 409 },
  reverse: { issued: 409, reserved: 409, confirmed: 'reversed', cancelled: 409, reversed: 'reversed', expired: 409 },
};
for (const action of ['confirm', 'cancel', 'reverse', 'reserve', 'constructor']) {
  for (const role of ['guest', 'client', 'owner', 'cashier', 'admin']) {
    for (const status of ['issued', 'reserved', 'confirmed', 'cancelled', 'reversed', 'expired']) {
      for (const expired of [false, true]) {
        test(`receipt action ${action}, role=${role}, status=${status}, elapsed=${expired}`, () => {
          const permission = () => checkCashierAction(action, role);
          if (!Object.hasOwn(matrix, action)) return fail(permission, 404, 'action_not_found');
          const roles = action === 'reverse' ? ['admin', 'owner'] : ['cashier'];
          if (!roles.includes(role)) return fail(permission, 403, 'forbidden');
          assert.doesNotThrow(permission);
          const outcome = action === 'confirm' && expired && status !== 'confirmed' ? 410 : matrix[action][status];
          const transition = () => nextReceiptStatus(action, status, expired);
          if (typeof outcome === 'string') assert.equal(transition(), outcome);
          else fail(transition, outcome, outcome === 410 ? 'challenge_expired' : 'invalid_transition');
        });
      }
    }
  }
}

for (const value of [undefined, null, '', '1', false, true, {}, [], NaN, Infinity, -Infinity, 0, -1, .1, 1.1, 100_000_000.1, 100_000_001, Object.create(null), [1], 1n, -1n, '0', '100000001', 'NaN', 'Infinity', ' ', '\t', new Number(2), { amount: 2 }, Number.MAX_SAFE_INTEGER, Number.MIN_SAFE_INTEGER, 1e50, -1e50, -0, -0.5, -10, 100_000_002, 101_000_000, 2 ** 32, 2 ** 53, '1.1', '01', '1e2', '0x1', '1,000', ['1'], [2, 3], ['2', '3'], Symbol('amount'), () => 1].entries()) {
  test(`receipt rejects invalid amount #${value[0] + 1}`, () => {
    fail(() => priceReceipt(value[1], offer(15, 0, null)), 400, 'invalid_number');
  });
}
