import { initiatePayment, verifyTransaction } from './aamarpay.ts';
import { createUploadTicket, destroyAsset } from './cloudinary.ts';
import * as sslcommerz from './sslcommerz.ts';
import { decryptMessage, encryptMessage } from './chat_crypto.ts';
import type { ChatKeys } from './chat_crypto.ts';
import {
  AamarPayConfig, ChatDb, CloudinaryConfig, FetchFn, GatewayName, HttpError, ManagersDb, MediaDb, PaymentOutcome, PaymentsDb,
  SslCommerzConfig, VerifiedTransaction,
} from './types.ts';

const JSON_HEADERS = { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store' };

export function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: JSON_HEADERS });
}

export function errorResponse(e: unknown, log: (m: string) => void = console.error): Response {
  if (e instanceof HttpError) return json({ error: { code: e.code, message: e.message } }, e.status);
  // Log the type only: unexpected errors could carry request details we must not persist.
  log(`unexpected error: ${e instanceof Error ? e.name : typeof e}`);
  return json({ error: { code: 'INTERNAL', message: 'Something went wrong. Please try again.' } }, 500);
}

export function bearer(req: Request): string {
  const h = req.headers.get('authorization') ?? '';
  const m = /^Bearer\s+(.+)$/i.exec(h);
  if (!m) throw new HttpError(401, 'UNAUTHENTICATED', 'Please sign in.');
  return m[1].trim();
}

/** Any failure to identify the caller is a 401, never a 500. */
async function authenticate(db: MediaDb, token: string) {
  try {
    return await db.whoAmI(token);
  } catch (e) {
    if (e instanceof HttpError && e.status !== 500) throw e;
    throw new HttpError(401, 'UNAUTHENTICATED', 'Please sign in.');
  }
}

async function readJson(req: Request): Promise<Record<string, unknown>> {
  const len = Number(req.headers.get('content-length') ?? '0');
  if (len > 65536) throw new HttpError(413, 'TOO_LARGE', 'Request is too large.');
  try {
    const v = await req.json();
    if (v && typeof v === 'object' && !Array.isArray(v)) return v as Record<string, unknown>;
  } catch { /* fall through */ }
  throw new HttpError(400, 'BAD_REQUEST', 'Send a JSON object.');
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const IDEM = /^[A-Za-z0-9_-]{8,64}$/;
const TRAN = /^[A-Za-z0-9]{8,32}$/;

// ------------------------------------------------------- payments-initiate
/**
 * `cfg` is the AamarPay configuration and `sslcommerz` the SSLCOMMERZ one. Either
 * may be missing: that gateway is then reported as unavailable instead of failing.
 */
export interface InitiateDeps { cfg?: AamarPayConfig; sslcommerz?: SslCommerzConfig; db: PaymentsDb; fetch: FetchFn }

/**
 * Authenticated customer starts an online payment for THEIR order with the
 * gateway they chose ("aamarpay", the default, or "sslcommerz"). The amount,
 * name and phone come from the stored order; nothing about money is read from
 * the request.
 */
export function makeInitiateHandler(deps: InitiateDeps) {
  return async (req: Request): Promise<Response> => {
    try {
      if (req.method !== 'POST') throw new HttpError(405, 'METHOD', 'Use POST.');
      const token = bearer(req);
      const body = await readJson(req);
      const orderId = String(body.orderId ?? '');
      if (!UUID.test(orderId)) throw new HttpError(400, 'ORDER_INVALID', 'Invalid order.');
      const key = body.idempotencyKey === undefined ? undefined : String(body.idempotencyKey);
      if (key !== undefined && !IDEM.test(key)) throw new HttpError(400, 'IDEMPOTENCY_INVALID', 'Invalid idempotency key.');

      const gateway = body.gateway === undefined || body.gateway === null ? 'aamarpay' : String(body.gateway);
      if (gateway !== 'aamarpay' && gateway !== 'sslcommerz') {
        throw new HttpError(400, 'GATEWAY_INVALID', 'Choose a valid payment gateway.');
      }
      // Checked BEFORE an attempt is created, so an unavailable gateway leaves no trace.
      if ((gateway === 'sslcommerz' && !deps.sslcommerz) || (gateway === 'aamarpay' && !deps.cfg)) {
        throw new HttpError(503, 'GATEWAY_UNAVAILABLE', 'This payment method is not available right now. Please choose another one.');
      }

      const info = await deps.db.startAttempt(token, orderId, key, gateway);
      const reply = (url: string) =>
        json({ paymentUrl: url, tranId: info.tranId, amountMinor: info.amountMinor, currency: info.currency, gateway });
      if (info.paymentUrl && info.status === 'initiated') return reply(info.paymentUrl);
      const url = gateway === 'sslcommerz'
        ? await sslcommerz.initiatePayment(deps.fetch, deps.sslcommerz!, info, info.customerAddress)
        : await initiatePayment(deps.fetch, deps.cfg!, info, info.customerAddress);
      await deps.db.attachUrl(info.tranId, url);
      return reply(url);
    } catch (e) {
      return errorResponse(e);
    }
  };
}

// ------------------------------------------------------- payments-callback
export interface CallbackDeps { cfg?: AamarPayConfig; sslcommerz?: SslCommerzConfig; db: PaymentsDb; fetch: FetchFn }

const MESSAGES: Record<string, string> = {
  paid: 'Payment received. You can close this page and return to the Top Tailers app.',
  already_processed: 'This payment was already recorded. You can close this page and return to the app.',
  duplicate_success: 'This order was already paid. The shop will review the extra payment. Please return to the app.',
  mismatch: 'We could not match this payment to your order. Please contact the shop and do not pay again.',
  failed: 'The payment did not complete. Return to the app and try again.',
  expired: 'The payment session expired. Return to the app and try again.',
  cancelled: 'Payment cancelled. Return to the app and try again whenever you are ready.',
  pending: 'We are still waiting for confirmation from the payment gateway. Return to the app and check your order in a moment.',
  ignored: 'This payment reference was already handled. Return to the app to see your order.',
};

async function readBodyTran(req: Request): Promise<string | undefined> {
  if (req.method !== 'POST') return undefined;
  const len = Number(req.headers.get('content-length') ?? '0');
  if (len > 65536) return undefined;
  const ct = req.headers.get('content-type') ?? '';
  try {
    // AamarPay posts mer_txnid, SSLCOMMERZ posts tran_id.
    if (ct.includes('application/x-www-form-urlencoded')) {
      const p = new URLSearchParams(await req.text());
      return p.get('mer_txnid') ?? p.get('tran_id') ?? undefined;
    }
    if (ct.includes('application/json')) {
      const j = await req.json() as Record<string, unknown>;
      if (typeof j.mer_txnid === 'string') return j.mer_txnid;
      return typeof j.tran_id === 'string' ? j.tran_id : undefined;
    }
  } catch { /* ignore malformed bodies */ }
  return undefined;
}

function reply(returnUrl: string | undefined, out: PaymentOutcome, status = 200): Response {
  if (returnUrl && status === 200) {
    const sep = returnUrl.includes('?') ? '&' : '?';
    const loc = `${returnUrl}${sep}order=${encodeURIComponent(out.orderId ?? '')}&result=${encodeURIComponent(out.outcome)}`;
    return new Response(null, { status: 303, headers: { Location: loc } });
  }
  return new Response(MESSAGES[out.outcome] ?? MESSAGES.pending, {
    status, headers: { 'Content-Type': 'text/plain; charset=utf-8', 'Cache-Control': 'no-store' },
  });
}

/**
 * Public endpoint for the gateways' success/fail redirects, cancel redirect and IPN
 * (AamarPay and SSLCOMMERZ). NOTHING in the request is trusted except the
 * transaction reference. The gateway that owns the attempt (stored in the
 * database, not taken from the request) is asked directly for the outcome, and the
 * database re-checks amount, currency, store and transaction id before marking a
 * payment paid.
 */
export function makeCallbackHandler(deps: CallbackDeps) {
  return async (req: Request): Promise<Response> => {
    try {
      if (req.method !== 'GET' && req.method !== 'POST') throw new HttpError(405, 'METHOD', 'Use GET or POST.');
      const url = new URL(req.url);
      const tranId = url.searchParams.get('tran') ?? (await readBodyTran(req)) ?? '';
      if (!TRAN.test(tranId)) throw new HttpError(400, 'BAD_REF', 'Invalid payment reference.');
      const kind = url.searchParams.get('r');

      const info = await deps.db.attemptInfo(tranId);
      if (!info) throw new HttpError(404, 'PAYMENT_UNKNOWN', 'Unknown payment reference.');
      const gateway: GatewayName = info.gateway === 'sslcommerz' ? 'sslcommerz' : 'aamarpay';
      const returnUrl = deps.cfg?.returnUrl ?? deps.sslcommerz?.returnUrl;

      let outcome: PaymentOutcome;
      try {
        let verified: VerifiedTransaction; let storeId: string;
        if (gateway === 'sslcommerz') {
          if (!deps.sslcommerz) throw new HttpError(503, 'GATEWAY_UNAVAILABLE', 'This payment method is not available right now.');
          verified = await sslcommerz.verifyTransaction(deps.fetch, deps.sslcommerz, tranId);
          storeId = deps.sslcommerz.storeId;
        } else {
          if (!deps.cfg) throw new HttpError(503, 'GATEWAY_UNAVAILABLE', 'This payment method is not available right now.');
          verified = await verifyTransaction(deps.fetch, deps.cfg, tranId);
          storeId = deps.cfg.storeId;
        }
        if (kind === 'cancel' && verified.statusCode !== '2') {
          outcome = await deps.db.recordCancel(tranId);
        } else {
          outcome = await deps.db.recordResult(tranId, verified, storeId);
        }
      } catch (e) {
        if (e instanceof HttpError && e.status === 502) {
          // Could not confirm with the provider: change nothing, tell the customer to check later.
          return reply(returnUrl, { outcome: 'pending', orderId: info.orderId }, 503);
        }
        throw e;
      }
      return reply(returnUrl, { ...outcome, orderId: outcome.orderId ?? info.orderId });
    } catch (e) {
      if (e instanceof HttpError) {
        return new Response(e.message, { status: e.status, headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
      }
      return errorResponse(e);
    }
  };
}

// ------------------------------------------------------- cloudinary-sign
export interface SignDeps { cfg: CloudinaryConfig; db: MediaDb; now?: () => number; newId?: () => string }

/** Returns a signed upload ticket. The server picks the public id, so clients cannot overwrite other assets. */
export function makeCloudinarySignHandler(deps: SignDeps) {
  return async (req: Request): Promise<Response> => {
    try {
      if (req.method !== 'POST') throw new HttpError(405, 'METHOD', 'Use POST.');
      const who = await authenticate(deps.db, bearer(req));
      const body = await readJson(req);
      const scope = String(body.scope ?? '');
      let publicId: string;
      let overwrite = false;
      if (scope === 'product') {
        if (who.role !== 'admin') throw new HttpError(403, 'FORBIDDEN', 'Only the shop admin can upload product images.');
        publicId = `toptailers/products/${(deps.newId ?? (() => crypto.randomUUID()))()}`;
      } else if (scope === 'complaint') {
        // Customers attach screenshots to their complaints; managers and the admin add evidence later.
        // The server picks the public id; the database only accepts attachments whose id was issued to the caller.
        publicId = `toptailers/complaints/${(deps.newId ?? (() => crypto.randomUUID()))()}`;
      } else if (scope === 'avatar') {
        publicId = `toptailers/avatars/${who.id}`;   // each user can only ever touch their own avatar
        overwrite = true;
      } else {
        throw new HttpError(400, 'SCOPE_INVALID', 'Unknown upload type.');
      }
      const ticket = await createUploadTicket(deps.cfg, publicId, { overwrite, now: deps.now });
      await deps.db.recordTicket(publicId, who.id);   // lets the cleanup job find uploads that never get used
      return json(ticket);
    } catch (e) {
      return errorResponse(e);
    }
  };
}

// ------------------------------------------------------- cloudinary-cleanup
export interface CleanupDeps { cfg: CloudinaryConfig; db: MediaDb; fetch: FetchFn; cronSecret?: string }

function safeEqual(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let r = 0;
  for (let i = 0; i < a.length; i++) r |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return r === 0;
}

/** Destroys queued Cloudinary assets. Callable by the admin or a scheduler holding the cron secret. */
export function makeCleanupHandler(deps: CleanupDeps) {
  return async (req: Request): Promise<Response> => {
    try {
      if (req.method !== 'POST') throw new HttpError(405, 'METHOD', 'Use POST.');
      const cron = req.headers.get('x-cron-secret');
      const cronOk = !!deps.cronSecret && !!cron && safeEqual(cron, deps.cronSecret);
      if (!cronOk) {
        const who = await authenticate(deps.db, bearer(req));
        if (who.role !== 'admin') throw new HttpError(403, 'FORBIDDEN', 'Only the shop admin can do this.');
      }
      await deps.db.queueOrphans();
      const ids = await deps.db.claimCleanup(20);
      const done: string[] = [];
      let failed = 0;
      for (const id of ids) {
        try { await destroyAsset(deps.fetch, deps.cfg, id); done.push(id); }
        catch (e) { failed++; await deps.db.failCleanup(id, e instanceof Error ? e.message : 'failed'); }
      }
      if (done.length) await deps.db.completeCleanup(done);
      return json({ processed: done.length, failed });
    } catch (e) {
      return errorResponse(e);
    }
  };
}

// ------------------------------------------------------- chat (encrypted support messages)
export interface ChatDeps { db: ChatDb; keys: ChatKeys; newId?: () => string }

const MAX_CHAT_CHARS = 2000;

/**
 * POST { action: 'send', sessionId, body } or { action: 'messages', sessionId, after? }.
 * Authorisation is decided by the database as the CALLER (RLS-grade rules live in SQL); this function
 * only encrypts on the way in and decrypts on the way out. Keys never leave this function.
 */
export function makeChatHandler(deps: ChatDeps) {
  return async (req: Request): Promise<Response> => {
    try {
      if (req.method !== 'POST') throw new HttpError(405, 'METHOD', 'Use POST.');
      const token = bearer(req);
      const body = await readJson(req);
      const action = String(body.action ?? '');
      const sessionId = String(body.sessionId ?? '');
      if (!UUID.test(sessionId)) throw new HttpError(400, 'CHAT_INVALID', 'Invalid chat.');

      if (action === 'send') {
        const text = typeof body.body === 'string' ? body.body.trim() : '';
        if (text.length < 1 || text.length > MAX_CHAT_CHARS) {
          throw new HttpError(400, 'MESSAGE_INVALID', `Write a message of up to ${MAX_CHAT_CHARS} characters.`);
        }
        const sender = await deps.db.prepareSend(token, sessionId);
        const id = (deps.newId ?? (() => crypto.randomUUID()))();
        const { ciphertext, keyVersion } = await encryptMessage(deps.keys, text, { sessionId, messageId: id, senderId: sender.senderId });
        const stored = await deps.db.store({ id, sessionId, senderId: sender.senderId, senderRole: sender.senderRole, ciphertext, keyVersion });
        return json({ message: { id: stored.id, sessionId, senderId: sender.senderId, senderRole: sender.senderRole, body: text, createdAt: stored.createdAt } });
      }

      if (action === 'messages') {
        let after: string | null = null;
        if (body.after !== undefined && body.after !== null) {
          const t = Date.parse(String(body.after));
          if (Number.isNaN(t)) throw new HttpError(400, 'CHAT_INVALID', 'Invalid time.');
          after = new Date(t).toISOString();
        }
        const scope = await deps.db.authorizeRead(token, sessionId);
        const rows = await deps.db.fetch(sessionId, scope, after, 200);
        const messages = [];
        for (const r of rows) {
          let text: string | null = null;
          try {
            text = await decryptMessage(deps.keys, r.ciphertext, r.keyVersion, { sessionId, messageId: r.id, senderId: r.senderId });
          } catch { /* altered, re-attributed or unknown-key message: never shown as genuine */ }
          messages.push({ id: r.id, sessionId, senderId: r.senderId, senderRole: r.senderRole, senderName: r.senderName,
            body: text, unreadable: text === null, createdAt: r.createdAt });
        }
        return json({ scope, messages });
      }
      throw new HttpError(400, 'ACTION_INVALID', 'Unknown action.');
    } catch (e) {
      return errorResponse(e);
    }
  };
}

// ------------------------------------------------------- admin-managers
export interface ManagersDeps { db: ManagersDb }

const EMAIL = /^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/;

/**
 * Admin-only account operations that need the service role: creating a manager's sign-in and
 * disabling/re-enabling/resetting it. Every other manager operation is a plain admin RPC.
 */
export function makeManagersHandler(deps: ManagersDeps) {
  return async (req: Request): Promise<Response> => {
    try {
      if (req.method !== 'POST') throw new HttpError(405, 'METHOD', 'Use POST.');
      const token = bearer(req);
      let who;
      try { who = await deps.db.whoAmI(token); } catch (e) {
        if (e instanceof HttpError && e.status !== 500) throw e;
        throw new HttpError(401, 'UNAUTHENTICATED', 'Please sign in.');
      }
      const body = await readJson(req);
      const action = String(body.action ?? '');

      // Customer suspension is a module permission (customers.suspend): the database decides, with the caller's own token.
      if (action === 'suspend_customer' || action === 'reactivate_customer') {
        if (who.role !== 'admin' && who.role !== 'manager') throw new HttpError(403, 'FORBIDDEN', 'You do not have permission to do this.');
        const customerId = String(body.customerId ?? '');
        if (!UUID.test(customerId)) throw new HttpError(400, 'CUSTOMER_INVALID', 'Invalid customer.');
        const suspend = action === 'suspend_customer';
        const customer = await deps.db.setCustomerSuspended(token, customerId, suspend, String(body.remarks ?? ''));
        await deps.db.setBanned(customerId, suspend);   // refresh tokens stop working too (only after the database accepted it)
        return json({ customer });
      }

      if (who.role !== 'admin') throw new HttpError(403, 'FORBIDDEN', 'Only the shop admin can manage managers.');

      if (action === 'create') {
        const name = String(body.name ?? '').trim();
        const email = String(body.email ?? '').trim().toLowerCase();
        const phone = String(body.phone ?? '').trim();
        const password = String(body.password ?? '');
        const roleId = String(body.roleId ?? '');
        if (name.length < 2 || name.length > 80) throw new HttpError(400, 'MANAGER_INVALID', 'Enter the manager\'s name.');
        if (!EMAIL.test(email) || email.length > 254) throw new HttpError(400, 'MANAGER_INVALID', 'Enter a valid email address.');
        if (password.length < 8 || password.length > 72) throw new HttpError(400, 'MANAGER_INVALID', 'Password must be 8 to 72 characters.');
        if (!UUID.test(roleId)) throw new HttpError(400, 'MANAGER_INVALID', 'Choose a role for the manager.');
        const id = await deps.db.createAuthUser({ email, password, name, phone });
        try {
          const manager = await deps.db.promote(id, roleId, who.id);
          return json({ manager }, 201);
        } catch (e) {
          // Never leave a half-created account behind (a customer sign-in nobody asked for).
          try { await deps.db.deleteAuthUser(id); } catch { /* best effort */ }
          throw e;
        }
      }

      // Bulk import: validate EVERY row first; create accounts one by one; if any creation fails, undo all of them
      // (all-or-nothing). `ok: true` is returned only after every account exists with its role.
      if (action === 'import') {
        const rows = Array.isArray(body.rows) ? body.rows as Record<string, unknown>[] : [];
        if (rows.length === 0) throw new HttpError(400, 'IMPORT_INVALID', 'The list has no rows.');
        if (rows.length > 100) throw new HttpError(400, 'IMPORT_INVALID', 'Import at most 100 managers at a time.');
        const errors: { row: number; message: string }[] = [];
        const seen = new Set<string>();
        const clean = rows.map((r, i) => {
          const row = i + 2;   // the sheet's header is row 1
          const name = String(r?.name ?? '').trim();
          const email = String(r?.email ?? '').trim().toLowerCase();
          const phone = String(r?.phone ?? '').trim();
          const password = String(r?.password ?? '');
          const roleId = String(r?.roleId ?? '');
          if (name.length < 2 || name.length > 80) errors.push({ row, message: 'Enter the manager\'s name.' });
          if (!EMAIL.test(email) || email.length > 254) errors.push({ row, message: 'Enter a valid email address.' });
          else if (seen.has(email)) errors.push({ row, message: 'This email appears more than once in the list.' });
          seen.add(email);
          if (password.length < 8 || password.length > 72) errors.push({ row, message: 'Password must be 8 to 72 characters.' });
          if (!UUID.test(roleId)) errors.push({ row, message: 'Unknown role.' });
          return { row, name, email, phone, password, roleId };
        });
        if (errors.length) return json({ ok: false, errors, created: 0 });
        const created: string[] = [];
        try {
          for (const c of clean) {
            try {
              const id = await deps.db.createAuthUser({ email: c.email, password: c.password, name: c.name, phone: c.phone });
              created.push(id);
              await deps.db.promote(id, c.roleId, who.id);
            } catch (e) {
              const message = e instanceof HttpError ? e.message : 'Could not create this account.';
              for (const id of created.splice(0)) { try { await deps.db.deleteAuthUser(id); } catch { /* best effort */ } }
              return json({ ok: false, errors: [{ row: c.row, message }], created: 0 });
            }
          }
        } catch (e) {
          for (const id of created.splice(0)) { try { await deps.db.deleteAuthUser(id); } catch { /* best effort */ } }
          throw e;
        }
        return json({ ok: true, errors: [], created: created.length }, 201);
      }

      if (action === 'restore') {
        const deletedId = String(body.deletedId ?? '');
        const password = String(body.password ?? '');
        if (!UUID.test(deletedId)) throw new HttpError(400, 'MANAGER_INVALID', 'Invalid deleted manager.');
        if (password.length < 8 || password.length > 72) throw new HttpError(400, 'MANAGER_INVALID', 'Password must be 8 to 72 characters.');
        const old = await deps.db.getDeletedManager(deletedId);
        const roleId = UUID.test(String(body.roleId ?? '')) ? String(body.roleId) : old.roleId;
        if (!roleId) throw new HttpError(400, 'MANAGER_INVALID', 'The old role no longer exists. Choose a role for the restored manager.');
        const id = await deps.db.createAuthUser({ email: old.email, password, name: old.name, phone: old.phone });
        try {
          const manager = await deps.db.promote(id, roleId, who.id);
          await deps.db.markRestored(deletedId, id, who.id, String(body.remarks ?? ''));
          return json({ manager }, 201);
        } catch (e) {
          try { await deps.db.deleteAuthUser(id); } catch { /* best effort */ }
          throw e;
        }
      }

      const target = String(body.managerId ?? '');
      if (!UUID.test(target)) throw new HttpError(400, 'MANAGER_INVALID', 'Invalid manager.');
      const ids = await deps.db.listManagerIds(token);
      if (!ids.includes(target)) throw new HttpError(404, 'MANAGER_NOT_FOUND', 'Manager not found.');

      if (action === 'block' || action === 'unblock') {
        const blocked = action === 'block';
        const manager = await deps.db.setBlocked(token, target, blocked, String(body.reason ?? ''));
        await deps.db.setBanned(target, blocked);   // refresh tokens stop working too
        return json({ manager });
      }
      if (action === 'reset_password') {
        const password = String(body.password ?? '');
        if (password.length < 8 || password.length > 72) throw new HttpError(400, 'MANAGER_INVALID', 'Password must be 8 to 72 characters.');
        await deps.db.setPassword(target, password);
        return json({ ok: true });
      }
      throw new HttpError(400, 'ACTION_INVALID', 'Unknown action.');
    } catch (e) {
      return errorResponse(e);
    }
  };
}
