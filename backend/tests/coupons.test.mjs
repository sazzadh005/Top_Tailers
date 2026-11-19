import test, { before } from 'node:test';
import assert from 'node:assert/strict';
import { freshDb, seed, rejects, line } from './harness.mjs';

let api, S;
before(async () => { api = await freshDb(); S = await seed(api); });
const quote = (uid, items, voucher = null) => api.rpc(uid, 'public.quote_pricing', [items, voucher]);
const save = (p) => api.rpc(S.adminId, 'public.admin_save_voucher', [p]);

test('admin can create, update, deactivate and delete a coupon', async () => {
  const created = await save({ code: 'eid20', title: 'Eid', kind: 'percent', value: 20, isNew: true });
  assert.equal(created.code, 'EID20');
  assert.deepEqual(created.productIds, []);
  assert.deepEqual(created.customerIds, []);

  await rejects(save({ code: 'EID20', kind: 'percent', value: 5, isNew: true }), 'already exists');
  await rejects(save({ code: 'NOSUCH', kind: 'percent', value: 5, isNew: false }), 'no longer exists');

  const updated = await save({ code: 'EID20', title: 'Eid', kind: 'fixed', value: 5000, isNew: false });
  assert.equal(updated.kind, 'fixed');
  assert.equal((await quote(S.rahim, [line(S.buttons, 2)], 'EID20')).voucherDiscountMinor, 5000);

  await api.rpc(S.adminId, 'public.admin_set_voucher_active', ['EID20', false]);
  assert.equal((await quote(S.rahim, [line(S.buttons)], 'EID20')).voucherNote, 'This voucher is not active.');

  await api.rpc(S.adminId, 'public.admin_delete_voucher', ['eid20']);
  assert.equal((await quote(S.rahim, [line(S.buttons)], 'EID20')).voucherNote, 'This voucher code is not valid.');
});

test('a coupon can be limited to specific products', async () => {
  await save({ code: 'ONLYBTN', kind: 'percent', value: 10, productIds: [S.buttons.id], isNew: true });
  const q = await quote(S.rahim, [line(S.buttons, 2), line(S.silk)], 'ONLYBTN');
  assert.equal(q.voucherDiscountMinor, 5000, '10% of the buttons line only');
  const none = await quote(S.rahim, [line(S.silk)], 'ONLYBTN');
  assert.equal(none.voucherDiscountMinor, 0);
  assert.match(none.voucherNote, /No eligible items/);
  await rejects(save({ code: 'BADPROD', kind: 'percent', value: 10, productIds: ['00000000-0000-0000-0000-000000000000'], isNew: true }), 'no longer exist');
});

test('a coupon can be limited to specific customers and is enforced for them only', async () => {
  const c = await save({ code: 'VIPONLY', kind: 'percent', value: 10, customerIds: [S.rahim], isPublic: true, isNew: true });
  assert.equal(c.isPublic, false, 'never advertised when limited to chosen customers');
  assert.equal((await quote(S.rahim, [line(S.buttons, 2)], 'VIPONLY')).voucherDiscountMinor, 5000);
  const other = await quote(S.nusrat, [line(S.buttons, 2)], 'VIPONLY');
  assert.equal(other.voucherDiscountMinor, 0);
  assert.equal(other.voucherNote, 'This voucher is not available for your account.');
  await rejects(api.rpc(S.nusrat, 'public.get_voucher', ['VIPONLY']), 'not available for your account');
  const mine = await api.rpc(S.rahim, 'public.get_voucher', ['VIPONLY']);
  assert.deepEqual(mine.customerIds, [S.rahim], 'customers never see other customers\' ids');
});

test('only the admin may manage coupons', async () => {
  const deny = 'Only the shop admin';
  await rejects(api.rpc(S.rahim, 'public.admin_delete_voucher', ['DEMO10']), deny);
  await rejects(api.rpc(S.rahim, 'public.admin_set_voucher_active', ['DEMO10', false]), deny);
  await rejects(api.rpc(S.rahim, 'public.admin_list_vouchers'), deny);
});
