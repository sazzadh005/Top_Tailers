import { AttemptStart, FetchFn, HttpError, SslCommerzConfig, VerifiedTransaction } from './types.ts';

// Endpoints and fields follow SSLCOMMERZ's official documentation:
//   Create session (form POST):          POST {base}/gwprocess/v4/api.php
//   Transaction query by transaction id: GET  {base}/validator/api/merchantTransIDvalidationAPI.php
// Docs: https://developer.sslcommerz.com/doc/v4/
// Sandbox base: https://sandbox.sslcommerz.com   Live base: https://securepay.sslcommerz.com
//
// Trust model (identical to AamarPay): redirects, IPN bodies and anything the app
// says are ignored. The outcome is read from SSLCOMMERZ's own server API using
// the store credentials, and the database re-checks amount, currency and ids.

/** SSLCOMMERZ limits tran_id to 30 characters. */
export const SSL_MAX_TRAN_ID = 30;

export function callbackUrls(cfg: SslCommerzConfig, tranId: string) {
  const base = `${cfg.functionsBase.replace(/\/$/, '')}/payments-callback?tran=${encodeURIComponent(tranId)}`;
  return { success: `${base}&r=success`, fail: `${base}&r=fail`, cancel: `${base}&r=cancel`, ipn: `${base}&r=ipn` };
}

/**
 * Form body for the session-create call. Amount, name and phone come from the
 * stored order. SSLCOMMERZ requires a city and postcode, which this shop does not
 * collect (the full address goes in cus_add1), so documented placeholders are sent.
 */
export function buildInitiateForm(cfg: SslCommerzConfig, info: AttemptStart, address: string): URLSearchParams {
  if (info.tranId.length > SSL_MAX_TRAN_ID) throw new HttpError(500, 'PAYMENT_CONFIG', 'Transaction id is too long.');
  const urls = callbackUrls(cfg, info.tranId);
  const f = new URLSearchParams();
  const put = (k: string, v: string) => f.set(k, v);
  put('store_id', cfg.storeId);
  put('store_passwd', cfg.storePassword);
  put('total_amount', info.amountDecimal);        // "500.00": decimal string, no symbols or commas
  put('currency', info.currency);
  put('tran_id', info.tranId);
  put('success_url', urls.success);
  put('fail_url', urls.fail);
  put('cancel_url', urls.cancel);
  put('ipn_url', urls.ipn);
  put('shipping_method', 'NO');
  put('product_name', info.description.slice(0, 200));
  put('product_category', 'Fashion');
  put('product_profile', 'general');
  put('cus_name', info.customerName);
  put('cus_email', info.customerEmail);
  put('cus_add1', address.slice(0, 100));
  put('cus_city', 'Dhaka');
  put('cus_postcode', '1000');
  put('cus_country', 'Bangladesh');
  put('cus_phone', info.customerPhone);
  return f;
}

/** Accepts only an https SSLCOMMERZ payment page, so a tampered response cannot redirect elsewhere. */
export function parseInitiateResponse(json: unknown): string {
  const j = json as { status?: unknown; GatewayPageURL?: unknown } | null;
  if (!j || String(j.status).toUpperCase() !== 'SUCCESS' || typeof j.GatewayPageURL !== 'string' || !j.GatewayPageURL) {
    throw new HttpError(502, 'GATEWAY_REJECTED', 'The payment gateway did not accept the request. Please try again.');
  }
  let url: URL;
  try { url = new URL(j.GatewayPageURL); } catch { url = new URL('http://invalid.invalid'); }
  if (url.protocol !== 'https:' || !(url.hostname === 'sslcommerz.com' || url.hostname.endsWith('.sslcommerz.com'))) {
    throw new HttpError(502, 'GATEWAY_REJECTED', 'The payment gateway returned an unexpected address.');
  }
  return url.toString();
}

export async function initiatePayment(fetchFn: FetchFn, cfg: SslCommerzConfig, info: AttemptStart, address: string): Promise<string> {
  let res: Response;
  try {
    res = await fetchFn(`${cfg.baseUrl}/gwprocess/v4/api.php`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
      body: buildInitiateForm(cfg, info, address).toString(),   // never logged: contains the store password
      signal: AbortSignal.timeout(15000),
    });
  } catch (e) {
    if (e instanceof HttpError) throw e;
    throw new HttpError(502, 'GATEWAY_UNREACHABLE', 'The payment gateway is not reachable right now. Please try again.');
  }
  let json: unknown = null;
  try { json = await res.json(); } catch { /* handled below */ }
  return parseInitiateResponse(json);
}

/** Maps an SSLCOMMERZ transaction status to the codes the database understands (2 paid, 7 failed, 3 expired, 0 pending). */
export function statusToCode(status: string | undefined): string {
  switch ((status ?? '').toUpperCase()) {
    case 'VALID':
    case 'VALIDATED':
      return '2';
    case 'FAILED':
    case 'CANCELLED':
      return '7';
    case 'EXPIRED':
      return '3';
    default:
      return '0';   // UNATTEMPTED, PENDING, INVALID_TRANSACTION, unknown: nothing was paid (yet)
  }
}

/**
 * Maps the "transaction query" answer to the fields the database checks.
 * The query returns every transaction recorded for the tran_id; a paid one wins,
 * otherwise the most recent one is used. Card data is never copied.
 */
export function normalizeVerification(json: unknown, cfg: Pick<SslCommerzConfig, 'storeId'>, tranId: string): VerifiedTransaction {
  const j = (json ?? {}) as Record<string, unknown>;
  const s = (v: unknown) => (v === undefined || v === null || v === '' ? undefined : String(v));
  const rows = (Array.isArray(j.element) ? j.element : [j])
    .filter((r): r is Record<string, unknown> => !!r && typeof r === 'object')
    .filter((r) => s(r.tran_id) === tranId);
  if (rows.length === 0) return { statusCode: '0' };
  const paid = rows.find((r) => statusToCode(s(r.status)) === '2');
  const row = paid ?? rows[rows.length - 1];
  return {
    statusCode: statusToCode(s(row.status)),
    payStatus: s(row.status),
    merTxnId: s(row.tran_id),
    pgTxnId: s(row.bank_tran_id) ?? s(row.val_id),
    amount: s(row.amount),
    currency: s(row.currency_type) ?? s(row.currency),
    storeId: cfg.storeId,   // the query is authenticated with OUR store credentials, so the answer is about our store
    paymentType: s(row.card_type),
  };
}

/**
 * Server-side verification via the transaction query API. This is the ONLY source
 * of truth for a payment. The store password travels in the query string as the
 * provider documents, so this URL must never be logged.
 */
export async function verifyTransaction(fetchFn: FetchFn, cfg: SslCommerzConfig, tranId: string): Promise<VerifiedTransaction> {
  const q = new URLSearchParams({ tran_id: tranId, store_id: cfg.storeId, store_passwd: cfg.storePassword });
  let res: Response;
  try {
    res = await fetchFn(`${cfg.baseUrl}/validator/api/merchantTransIDvalidationAPI.php?${q.toString()}`, { method: 'GET', signal: AbortSignal.timeout(15000) });
  } catch {
    throw new HttpError(502, 'VERIFY_UNREACHABLE', 'Could not reach the payment gateway to confirm the payment.');
  }
  if (!res.ok) throw new HttpError(502, 'VERIFY_FAILED', 'The payment gateway could not confirm the payment.');
  let json: unknown;
  try { json = await res.json(); } catch { throw new HttpError(502, 'VERIFY_FAILED', 'The payment gateway returned an unreadable answer.'); }
  return normalizeVerification(json, cfg, tranId);
}
