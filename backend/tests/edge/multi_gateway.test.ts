// Handler-level tests for choosing between AamarPay and SSLCOMMERZ. They use an in-memory
// fake database and fake gateways (no network, no PGlite); the SQL itself is covered in payments.test.mjs.
import test from 'node:test';
import assert from 'node:assert/strict';
import { makeCallbackHandler, makeInitiateHandler } from '../../supabase/functions/_shared/handlers.ts';
import type {
  AamarPayConfig, AttemptInfo, AttemptStart, GatewayName, PaymentOutcome, PaymentsDb, SslCommerzConfig, VerifiedTransaction,
} from '../../supabase/functions/_shared/types.ts';

const ORDER = '33333333-3333-3333-3333-333333333333';
const aamar: AamarPayConfig = { baseUrl: 'https://sandbox.aamarpay.com', storeId: 'aamarpaytest', signatureKey: 'AAMAR-KEY-DO-NOT-LEAK', functionsBase: 'https://p.supabase.co/functions/v1' };
const ssl: SslCommerzConfig = { baseUrl: 'https://sandbox.sslcommerz.com', storeId: 'sslstore', storePassword: 'SSL-PASS-DO-NOT-LEAK', functionsBase: 'https://p.supabase.co/functions/v1' };

function fakeDb() {
  const attempts = new Map<string, AttemptStart & { gateway: GatewayName }>();
  const results: { tranId: string; v: VerifiedTransaction; store: string }[] = [];
  const cancels: string[] = [];
  let n = 0;
  const db: PaymentsDb = {
    async startAttempt(_token, orderId, key, gateway) {
      const g = gateway ?? 'aamarpay';
      const idem = key ? `${orderId}:${key}` : '';
      for (const a of attempts.values()) if (idem && (a as any).idem === idem) return a;
      const tranId = `TTF${String(++n).padStart(24, '0')}`;
      const a = {
        tranId, amountMinor: 50000, amountDecimal: '500.00', currency: 'BDT', orderId, orderReference: 'TTF-1', customerName: 'Rahim',
        customerEmail: 'r@example.com', customerPhone: '01712345678', customerAddress: 'Gazipur', description: 'Order TTF-1',
        paymentUrl: null, status: 'initiated', gateway: g, idem,
      } as AttemptStart & { gateway: GatewayName };
      attempts.set(tranId, a);
      return a;
    },
    async attachUrl(t, u) { attempts.get(t)!.paymentUrl = u; },
    async attemptInfo(t): Promise<AttemptInfo | null> {
      const a = attempts.get(t);
      return a ? { tranId: a.tranId, orderId: a.orderId, amountMinor: a.amountMinor, currency: a.currency, status: a.status, gateway: a.gateway } : null;
    },
    async recordResult(tranId, v, store): Promise<PaymentOutcome> {
      results.push({ tranId, v, store });
      return { outcome: v.statusCode === '2' ? 'paid' : 'pending', orderId: ORDER };
    },
    async recordCancel(tranId): Promise<PaymentOutcome> { cancels.push(tranId); return { outcome: 'cancelled', orderId: ORDER }; },
  };
  return { db, attempts, results, cancels };
}

function fakeNet() {
  const calls: string[] = [];
  const fetch = async (url: string, init?: RequestInit): Promise<Response> => {
    const u = new URL(url);
    calls.push(`${init?.method ?? 'GET'} ${u.host}${u.pathname}`);
    if (u.host === 'sandbox.aamarpay.com' && u.pathname === '/jsonpost.php') {
      return new Response(JSON.stringify({ result: 'true', payment_url: 'https://sandbox.aamarpay.com/paynow.php?track=A' }));
    }
    if (u.host === 'sandbox.sslcommerz.com' && u.pathname === '/gwprocess/v4/api.php') {
      return new Response(JSON.stringify({ status: 'SUCCESS', GatewayPageURL: 'https://sandbox.sslcommerz.com/EasyCheckOut/S' }));
    }
    if (u.host === 'sandbox.sslcommerz.com' && u.pathname === '/validator/api/merchantTransIDvalidationAPI.php') {
      const id = u.searchParams.get('tran_id')!;
      return new Response(JSON.stringify({ APIConnect: 'DONE', no_of_trans_found: 1, element: [{ status: 'VALID', tran_id: id, amount: '500.00', currency_type: 'BDT', bank_tran_id: 'BANK1', card_type: 'bKash' }] }));
    }
    if (u.host === 'sandbox.aamarpay.com' && u.pathname === '/api/v1/trxcheck/request.php') {
      const id = u.searchParams.get('request_id')!;
      return new Response(JSON.stringify({ mer_txnid: id, pg_txnid: 'PG1', status_code: '2', amount: '500.00', currency: 'BDT', store_id: 'aamarpaytest' }));
    }
    return new Response('nope', { status: 404 });
  };
  return { calls, fetch };
}

const initReq = (body: Record<string, unknown>) =>
  new Request('https://x/payments-initiate', { method: 'POST', headers: { authorization: 'Bearer tok', 'content-type': 'application/json' }, body: JSON.stringify(body) });

test('the customer chooses the gateway: SSLCOMMERZ and AamarPay each open their own page', async () => {
  const { db, attempts } = fakeDb(); const net = fakeNet();
  const h = makeInitiateHandler({ cfg: aamar, sslcommerz: ssl, db, fetch: net.fetch });

  const s = await (await h(initReq({ orderId: ORDER, gateway: 'sslcommerz', idempotencyKey: 'key-ssl-0001' }))).json();
  assert.equal(s.gateway, 'sslcommerz');
  assert.equal(s.paymentUrl, 'https://sandbox.sslcommerz.com/EasyCheckOut/S');
  assert.equal(attempts.get(s.tranId)!.gateway, 'sslcommerz');

  const a = await (await h(initReq({ orderId: ORDER, gateway: 'aamarpay', idempotencyKey: 'key-aam-0001' }))).json();
  assert.equal(a.gateway, 'aamarpay');
  assert.match(a.paymentUrl, /aamarpay\.com/);

  assert.deepEqual(net.calls, ['POST sandbox.sslcommerz.com/gwprocess/v4/api.php', 'POST sandbox.aamarpay.com/jsonpost.php']);
});

test('no gateway in the request means AamarPay (older app versions keep working)', async () => {
  const { db, attempts } = fakeDb(); const net = fakeNet();
  const h = makeInitiateHandler({ cfg: aamar, sslcommerz: ssl, db, fetch: net.fetch });
  const r = await (await h(initReq({ orderId: ORDER }))).json();
  assert.equal(r.gateway, 'aamarpay');
  assert.equal(attempts.get(r.tranId)!.gateway, 'aamarpay');
});

test('an unknown gateway is rejected and an unconfigured one reports unavailable without creating an attempt', async () => {
  const { db, attempts } = fakeDb(); const net = fakeNet();
  const onlyAamar = makeInitiateHandler({ cfg: aamar, db, fetch: net.fetch });
  const bad = await onlyAamar(initReq({ orderId: ORDER, gateway: 'paypal' }));
  assert.equal(bad.status, 400);
  assert.equal((await bad.json()).error.code, 'GATEWAY_INVALID');
  const down = await onlyAamar(initReq({ orderId: ORDER, gateway: 'sslcommerz' }));
  assert.equal(down.status, 503);
  assert.equal((await down.json()).error.code, 'GATEWAY_UNAVAILABLE');
  assert.equal(attempts.size, 0, 'no attempt for an unavailable gateway');
  const onlySsl = makeInitiateHandler({ sslcommerz: ssl, db, fetch: net.fetch });
  assert.equal((await onlySsl(initReq({ orderId: ORDER, gateway: 'aamarpay' }))).status, 503);
  assert.equal((await onlySsl(initReq({ orderId: ORDER, gateway: 'sslcommerz' }))).status, 200);
});

test('a retry with the same key reuses the open attempt and does not call the gateway again', async () => {
  const { db } = fakeDb(); const net = fakeNet();
  const h = makeInitiateHandler({ cfg: aamar, sslcommerz: ssl, db, fetch: net.fetch });
  const one = await (await h(initReq({ orderId: ORDER, gateway: 'sslcommerz', idempotencyKey: 'same-key-001' }))).json();
  const two = await (await h(initReq({ orderId: ORDER, gateway: 'sslcommerz', idempotencyKey: 'same-key-001' }))).json();
  assert.equal(one.tranId, two.tranId);
  assert.equal(one.paymentUrl, two.paymentUrl);
  assert.equal(net.calls.length, 1);
});

const cbReq = (tran: string, r: string, method = 'GET', body?: string, ct = 'application/x-www-form-urlencoded') =>
  new Request(`https://x/payments-callback?tran=${tran}&r=${r}`, { method, headers: body ? { 'content-type': ct } : {}, body });

test('the callback verifies with the gateway that owns the attempt, never the one the request claims', async () => {
  const { db, results } = fakeDb(); const net = fakeNet();
  const init = makeInitiateHandler({ cfg: aamar, sslcommerz: ssl, db, fetch: net.fetch });
  const cb = makeCallbackHandler({ cfg: aamar, sslcommerz: ssl, db, fetch: net.fetch });
  const s = await (await init(initReq({ orderId: ORDER, gateway: 'sslcommerz' }))).json();
  net.calls.length = 0;
  // SSLCOMMERZ posts the result to the success url as a form body (cross-site browser POST)
  const res = await cb(cbReq(s.tranId, 'success', 'POST', `tran_id=${s.tranId}&val_id=FORGED&status=VALID&amount=1.00`));
  assert.equal(res.status, 200);
  assert.deepEqual(net.calls, ['GET sandbox.sslcommerz.com/validator/api/merchantTransIDvalidationAPI.php']);
  assert.equal(results.length, 1);
  assert.equal(results[0].store, 'sslstore');
  assert.equal(results[0].v.statusCode, '2');
  assert.equal(results[0].v.amount, '500.00', 'the amount is the gateway\'s, not the forged form value');

  const a = await (await init(initReq({ orderId: ORDER, gateway: 'aamarpay' }))).json();
  net.calls.length = 0;
  await cb(cbReq(a.tranId, 'success'));
  assert.deepEqual(net.calls, ['GET sandbox.aamarpay.com/api/v1/trxcheck/request.php']);
  assert.equal(results[1].store, 'aamarpaytest');
});

test('IPN with the reference only in the SSLCOMMERZ form body is understood', async () => {
  const { db, results } = fakeDb(); const net = fakeNet();
  const init = makeInitiateHandler({ cfg: aamar, sslcommerz: ssl, db, fetch: net.fetch });
  const cb = makeCallbackHandler({ cfg: aamar, sslcommerz: ssl, db, fetch: net.fetch });
  const s = await (await init(initReq({ orderId: ORDER, gateway: 'sslcommerz' }))).json();
  const res = await cb(new Request('https://x/payments-callback', {
    method: 'POST', headers: { 'content-type': 'application/x-www-form-urlencoded' }, body: `tran_id=${s.tranId}&status=VALID`,
  }));
  assert.equal(res.status, 200);
  assert.equal(results.length, 1);
  const json = await cb(new Request('https://x/payments-callback', {
    method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ tran_id: s.tranId }),
  }));
  assert.equal(json.status, 200);
});

test('cancel redirect cancels only when SSLCOMMERZ confirms nothing was paid', async () => {
  const { db, cancels, results } = fakeDb();
  const init = makeInitiateHandler({ sslcommerz: ssl, db, fetch: fakeNet().fetch });
  const s = await (await init(initReq({ orderId: ORDER, gateway: 'sslcommerz' }))).json();
  const unpaid = async (u: string) => {
    void u;
    return new Response(JSON.stringify({ APIConnect: 'DONE', no_of_trans_found: 1, element: [{ status: 'CANCELLED', tran_id: s.tranId }] }));
  };
  const cb = makeCallbackHandler({ sslcommerz: ssl, db, fetch: unpaid });
  await cb(cbReq(s.tranId, 'cancel', 'POST', `tran_id=${s.tranId}`));
  assert.deepEqual(cancels, [s.tranId]);
  assert.equal(results.length, 0);
  // a forged "cancel" cannot undo a payment the gateway says is valid
  const cb2 = makeCallbackHandler({ sslcommerz: ssl, db, fetch: fakeNet().fetch });
  await cb2(cbReq(s.tranId, 'cancel'));
  assert.equal(cancels.length, 1);
  assert.equal(results.length, 1);
});

test('if the gateway cannot be reached nothing changes; an unconfigured gateway never marks anything paid', async () => {
  const { db, results, cancels } = fakeDb();
  const init = makeInitiateHandler({ cfg: aamar, sslcommerz: ssl, db, fetch: fakeNet().fetch });
  const s = await (await init(initReq({ orderId: ORDER, gateway: 'sslcommerz' }))).json();
  const down = makeCallbackHandler({ sslcommerz: ssl, db, fetch: async () => { throw new Error('network down'); } });
  const res = await down(cbReq(s.tranId, 'success'));
  assert.equal(res.status, 503);
  const unconfigured = makeCallbackHandler({ cfg: aamar, db, fetch: fakeNet().fetch });
  assert.equal((await unconfigured(cbReq(s.tranId, 'success'))).status, 503);
  assert.equal(results.length + cancels.length, 0);
});

test('the return url is honoured for either gateway and secrets never appear in responses', async () => {
  const { db } = fakeDb(); const net = fakeNet();
  const sslR = { ...ssl, returnUrl: 'io.supabase.toptailers://payment-result' };
  const init = makeInitiateHandler({ sslcommerz: sslR, db, fetch: net.fetch });
  const s = await (await init(initReq({ orderId: ORDER, gateway: 'sslcommerz' }))).json();
  const cb = makeCallbackHandler({ sslcommerz: sslR, db, fetch: net.fetch });
  const res = await cb(cbReq(s.tranId, 'success'));
  assert.equal(res.status, 303);
  assert.equal(res.headers.get('location'), `io.supabase.toptailers://payment-result?order=${ORDER}&result=paid`);
  const all = JSON.stringify(s) + (res.headers.get('location') ?? '') + (await res.text());
  assert.ok(!all.includes('SSL-PASS') && !all.includes('AAMAR-KEY'));
});
