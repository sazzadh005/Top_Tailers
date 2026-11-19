import test from 'node:test';
import assert from 'node:assert/strict';
import {
  buildInitiateForm, callbackUrls, initiatePayment, normalizeVerification, parseInitiateResponse, statusToCode, verifyTransaction,
} from '../../supabase/functions/_shared/sslcommerz.ts';
import { loadPaymentConfigs, loadSslCommerzConfig } from '../../supabase/functions/_shared/env.ts';
import type { AttemptStart, SslCommerzConfig } from '../../supabase/functions/_shared/types.ts';

const cfg: SslCommerzConfig = {
  baseUrl: 'https://sandbox.sslcommerz.com', storeId: 'testbox', storePassword: 'STORE-PASS-DO-NOT-LEAK',
  functionsBase: 'https://proj.supabase.co/functions/v1',
};
const info: AttemptStart = {
  tranId: 'TTFabcdef0123456789abcdef0', amountMinor: 50000, amountDecimal: '500.00', currency: 'BDT',
  orderId: '33333333-3333-3333-3333-333333333333', orderReference: 'TTF-261020-ABCD', customerName: 'Rahim Uddin',
  customerEmail: 'rahim@example.com', customerPhone: '01712345678', customerAddress: 'House 12, Road 4, Gazipur',
  description: 'Order TTF-261020-ABCD', paymentUrl: null, status: 'initiated', gateway: 'sslcommerz',
};

test('session body carries every field SSLCOMMERZ documents as required', () => {
  const f = buildInitiateForm(cfg, info, info.customerAddress);
  for (const k of ['store_id', 'store_passwd', 'total_amount', 'currency', 'tran_id', 'success_url', 'fail_url', 'cancel_url',
    'shipping_method', 'product_name', 'product_category', 'product_profile',
    'cus_name', 'cus_email', 'cus_add1', 'cus_city', 'cus_postcode', 'cus_country', 'cus_phone']) {
    assert.ok((f.get(k) ?? '') !== '', `missing ${k}`);
  }
  assert.equal(f.get('total_amount'), '500.00');
  assert.equal(f.get('currency'), 'BDT');
  assert.equal(f.get('store_id'), 'testbox');
  assert.equal(f.get('shipping_method'), 'NO');
  assert.equal(f.get('cus_add1'), 'House 12, Road 4, Gazipur');
  assert.ok(f.get('tran_id')!.length <= 30, 'tran_id is limited to 30 characters');
});

test('callback URLs point at our function, identify the attempt and include an IPN url', () => {
  const u = callbackUrls(cfg, info.tranId);
  assert.equal(u.success, `https://proj.supabase.co/functions/v1/payments-callback?tran=${info.tranId}&r=success`);
  assert.ok(u.fail.endsWith('&r=fail') && u.cancel.endsWith('&r=cancel') && u.ipn.endsWith('&r=ipn'));
});

test('over-long transaction ids are refused before anything is sent', () => {
  assert.throws(() => buildInitiateForm(cfg, { ...info, tranId: 'x'.repeat(31) }, 'a'), /too long/);
});

test('only an https sslcommerz.com payment page is accepted from the gateway', () => {
  const ok = 'https://sandbox.sslcommerz.com/EasyCheckOut/testcde5a4';
  assert.equal(parseInitiateResponse({ status: 'SUCCESS', GatewayPageURL: ok }), ok);
  assert.equal(parseInitiateResponse({ status: 'success', GatewayPageURL: 'https://securepay.sslcommerz.com/gw/x' }), 'https://securepay.sslcommerz.com/gw/x');
  for (const bad of [
    null, {}, { status: 'FAILED', failedreason: 'Invalid Store ID' }, { status: 'SUCCESS' }, { status: 'SUCCESS', GatewayPageURL: '' },
    { status: 'SUCCESS', GatewayPageURL: 'http://sandbox.sslcommerz.com/x' },
    { status: 'SUCCESS', GatewayPageURL: 'https://evil.example/x' },
    { status: 'SUCCESS', GatewayPageURL: 'https://sslcommerz.com.evil.example/x' },
    { status: 'SUCCESS', GatewayPageURL: 'javascript:alert(1)' },
    { status: 'SUCCESS', GatewayPageURL: 'not a url' },
  ]) assert.throws(() => parseInitiateResponse(bad), /payment gateway/, JSON.stringify(bad));
});

test('initiatePayment posts a form to /gwprocess/v4/api.php and surfaces failures safely', async () => {
  let seen: { url: string; ct: string | null; body: URLSearchParams } | null = null;
  const good = async (url: string, init?: RequestInit) => {
    seen = { url, ct: new Headers(init?.headers).get('content-type'), body: new URLSearchParams(String(init?.body)) };
    return new Response(JSON.stringify({ status: 'SUCCESS', GatewayPageURL: 'https://sandbox.sslcommerz.com/EasyCheckOut/Z' }));
  };
  assert.equal(await initiatePayment(good, cfg, info, 'addr'), 'https://sandbox.sslcommerz.com/EasyCheckOut/Z');
  assert.equal(seen!.url, 'https://sandbox.sslcommerz.com/gwprocess/v4/api.php');
  assert.equal(seen!.ct, 'application/x-www-form-urlencoded');
  assert.equal(seen!.body.get('tran_id'), info.tranId);
  await assert.rejects(initiatePayment(async () => { throw new Error('boom STORE-PASS-DO-NOT-LEAK'); }, cfg, info, 'a'),
    (e: Error) => /not reachable/.test(e.message) && !e.message.includes('STORE-PASS'));
  await assert.rejects(initiatePayment(async () => new Response('<html>nope</html>'), cfg, info, 'a'), /did not accept/);
  await assert.rejects(initiatePayment(async () => new Response(JSON.stringify({ status: 'FAILED', failedreason: 'Invalid Store ID or password STORE-PASS-DO-NOT-LEAK' })), cfg, info, 'a'),
    (e: Error) => /did not accept/.test(e.message) && !e.message.includes('STORE-PASS'));
});

test('statuses map to the codes the database understands', () => {
  assert.equal(statusToCode('VALID'), '2');
  assert.equal(statusToCode('validated'), '2');
  assert.equal(statusToCode('FAILED'), '7');
  assert.equal(statusToCode('CANCELLED'), '7');
  assert.equal(statusToCode('EXPIRED'), '3');
  for (const s of ['UNATTEMPTED', 'PENDING', 'INVALID_TRANSACTION', 'whatever', '', undefined]) assert.equal(statusToCode(s), '0', String(s));
});

const row = (o: Record<string, unknown> = {}) => ({
  status: 'VALID', tran_id: info.tranId, val_id: 'VAL123', amount: '500.00', store_amount: '487.50', bank_tran_id: 'BANK-TXN-9',
  currency_type: 'BDT', card_type: 'BKASH-BKash', card_no: '01XXXXXXXXX', ...o,
});

test('verification maps the transaction query answer and drops card data', async () => {
  let url = '';
  const f = async (u: string) => { url = u; return new Response(JSON.stringify({ APIConnect: 'DONE', no_of_trans_found: 1, element: [row()] })); };
  const v = await verifyTransaction(f, cfg, info.tranId);
  assert.deepEqual(v, {
    statusCode: '2', payStatus: 'VALID', merTxnId: info.tranId, pgTxnId: 'BANK-TXN-9', amount: '500.00', currency: 'BDT',
    storeId: 'testbox', paymentType: 'BKASH-BKash',
  });
  const q = new URL(url);
  assert.equal(q.pathname, '/validator/api/merchantTransIDvalidationAPI.php');
  assert.equal(q.searchParams.get('tran_id'), info.tranId);
  assert.equal(q.searchParams.get('store_id'), 'testbox');
  assert.equal(q.searchParams.get('store_passwd'), cfg.storePassword);
});

test('a paid record wins over earlier failed ones; unrelated or empty answers are never a success', () => {
  const failedThenPaid = { element: [row({ status: 'FAILED' }), row({ status: 'VALIDATED', bank_tran_id: 'B2' })] };
  assert.equal(normalizeVerification(failedThenPaid, cfg, info.tranId).statusCode, '2');
  assert.equal(normalizeVerification(failedThenPaid, cfg, info.tranId).pgTxnId, 'B2');
  const paidThenNothing = { element: [row({ status: 'FAILED' })] };
  assert.equal(normalizeVerification(paidThenNothing, cfg, info.tranId).statusCode, '7');
  // a record for another transaction must not count
  assert.equal(normalizeVerification({ element: [row({ tran_id: 'OTHER' })] }, cfg, info.tranId).statusCode, '0');
  assert.equal(normalizeVerification({ no_of_trans_found: 0, element: [] }, cfg, info.tranId).statusCode, '0');
  assert.equal(normalizeVerification({}, cfg, info.tranId).statusCode, '0');
  assert.equal(normalizeVerification(null, cfg, info.tranId).statusCode, '0');
  // the single-object shape of the validation API is understood too
  assert.equal(normalizeVerification(row(), cfg, info.tranId).statusCode, '2');
  // falls back to val_id when there is no bank transaction id
  assert.equal(normalizeVerification(row({ bank_tran_id: '' }), cfg, info.tranId).pgTxnId, 'VAL123');
});

test('verification failures never pretend success and never expose the password', async () => {
  await assert.rejects(verifyTransaction(async () => { throw new Error('GET with STORE-PASS-DO-NOT-LEAK failed'); }, cfg, 'T'),
    (e: Error) => /not reach/.test(e.message) && !e.message.includes('STORE-PASS'));
  await assert.rejects(verifyTransaction(async () => new Response('x', { status: 500 }), cfg, 'T'), /could not confirm/);
  await assert.rejects(verifyTransaction(async () => new Response('<html>'), cfg, 'T'), /unreadable/);
});

test('configuration: hosts are restricted and half-configured gateways fail loudly', () => {
  const env = (o: Record<string, string>) => (n: string) => o[n];
  const base = { SUPABASE_URL: 'https://proj.supabase.co', SSLCOMMERZ_STORE_ID: 'testbox', SSLCOMMERZ_STORE_PASSWORD: 'pw' };
  assert.equal(loadSslCommerzConfig(env(base)).baseUrl, 'https://sandbox.sslcommerz.com');
  assert.equal(loadSslCommerzConfig(env({ ...base, SSLCOMMERZ_BASE_URL: 'https://securepay.sslcommerz.com/' })).baseUrl, 'https://securepay.sslcommerz.com');
  assert.throws(() => loadSslCommerzConfig(env({ ...base, SSLCOMMERZ_BASE_URL: 'https://evil.example' })), /SSLCOMMERZ_BASE_URL/);
  assert.throws(() => loadSslCommerzConfig(env({ SUPABASE_URL: 'https://p.supabase.co', SSLCOMMERZ_STORE_ID: 'x' })), /SSLCOMMERZ_STORE_PASSWORD/);

  const aamar = { AAMARPAY_STORE_ID: 's', AAMARPAY_SIGNATURE_KEY: 'k' };
  const both = loadPaymentConfigs(env({ ...base, ...aamar }));
  assert.ok(both.aamarpay && both.sslcommerz);
  const onlySsl = loadPaymentConfigs(env(base));
  assert.ok(!onlySsl.aamarpay && onlySsl.sslcommerz);
  const onlyAamar = loadPaymentConfigs(env({ SUPABASE_URL: 'https://p.supabase.co', ...aamar }));
  assert.ok(onlyAamar.aamarpay && !onlyAamar.sslcommerz);
  assert.throws(() => loadPaymentConfigs(env({ SUPABASE_URL: 'https://p.supabase.co' })), /No payment gateway is configured/);
  assert.throws(() => loadPaymentConfigs(env({ SUPABASE_URL: 'https://p.supabase.co', AAMARPAY_STORE_ID: 's' })), /AAMARPAY_SIGNATURE_KEY/);
});
