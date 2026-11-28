// Shared types. These modules are runtime-neutral (Deno and Node) so they can
// be unit tested; only the index.ts entry points touch Deno or supabase-js.

export interface AamarPayConfig {
  /** https://sandbox.aamarpay.com (sandbox) or https://secure.aamarpay.com (live) */
  baseUrl: string;
  storeId: string;
  /** SECRET. Comes from Edge Function secrets only. Never logged, never returned. */
  signatureKey: string;
  /** Public base of this project's functions, e.g. https://<ref>.supabase.co/functions/v1 */
  functionsBase: string;
  /** Optional page or deep link the browser is sent to after the callback. */
  returnUrl?: string;
}

export type GatewayName = 'aamarpay' | 'sslcommerz';

export interface SslCommerzConfig {
  /** https://sandbox.sslcommerz.com (sandbox) or https://securepay.sslcommerz.com (live) */
  baseUrl: string;
  storeId: string;
  /** SECRET (the "store password"). Comes from Edge Function secrets only. Never logged, never returned. */
  storePassword: string;
  /** Public base of this project's functions, e.g. https://<ref>.supabase.co/functions/v1 */
  functionsBase: string;
  /** Optional page or deep link the browser is sent to after the callback. */
  returnUrl?: string;
}

export interface CloudinaryConfig {
  cloudName: string;
  apiKey: string;
  /** SECRET. Comes from Edge Function secrets only. */
  apiSecret: string;
}

export interface AttemptStart {
  tranId: string;
  amountMinor: number;
  amountDecimal: string;
  currency: string;
  orderId: string;
  orderReference: string;
  customerName: string;
  customerEmail: string;
  customerPhone: string;
  customerAddress: string;
  description: string;
  paymentUrl: string | null;
  status: string;
  /** Which gateway this attempt belongs to. Older databases omit it: that means AamarPay. */
  gateway?: GatewayName;
}

export interface AttemptInfo {
  tranId: string;
  orderId: string;
  amountMinor: number;
  currency: string;
  status: string;
  gateway?: GatewayName;
}

/** What the server learned from the provider's verification API. */
export interface VerifiedTransaction {
  statusCode: string;
  payStatus?: string;
  merTxnId?: string;
  pgTxnId?: string;
  amount?: string;
  currency?: string;
  storeId?: string;
  paymentType?: string;
}

export interface PaymentOutcome {
  outcome: string;
  orderId?: string;
  reason?: string;
}

export interface PaymentsDb {
  /** Runs with the CUSTOMER's JWT, so ownership is enforced by the database. */
  startAttempt(accessToken: string, orderId: string, idempotencyKey?: string, gateway?: GatewayName): Promise<AttemptStart>;
  attachUrl(tranId: string, url: string): Promise<void>;
  attemptInfo(tranId: string): Promise<AttemptInfo | null>;
  recordResult(tranId: string, verified: VerifiedTransaction, expectedStore: string): Promise<PaymentOutcome>;
  recordCancel(tranId: string): Promise<PaymentOutcome>;
}

export interface WhoAmI {
  id: string;
  role: 'customer' | 'manager' | 'admin';
}

export interface MediaDb {
  whoAmI(accessToken: string): Promise<WhoAmI>;
  recordTicket(publicId: string, userId: string): Promise<void>;
  queueOrphans(): Promise<number>;
  claimCleanup(limit: number): Promise<string[]>;
  completeCleanup(ids: string[]): Promise<void>;
  failCleanup(id: string, error: string): Promise<void>;
}

// ----- support chat -----
export interface ChatSender { senderId: string; senderRole: 'customer' | 'officer' }
export interface ChatRow {
  id: string; senderId: string; senderRole: string; senderName: string;
  ciphertext: string; keyVersion: number; createdAt: string;
}
export interface ChatDb {
  /** Runs as the caller: may they send to this session right now? (also counts as customer activity) */
  prepareSend(token: string, sessionId: string): Promise<ChatSender>;
  /** Service role: stores ciphertext only. */
  store(m: { id: string; sessionId: string; senderId: string; senderRole: string; ciphertext: string; keyVersion: number }): Promise<{ id: string; createdAt: string }>;
  /** Runs as the caller: may they read this session, and is it active or history? */
  authorizeRead(token: string, sessionId: string): Promise<'active' | 'history'>;
  fetch(sessionId: string, scope: 'active' | 'history', after: string | null, limit: number): Promise<ChatRow[]>;
}

// ----- manager accounts (admin only) -----
export interface ManagersDb {
  /** Runs as the caller. */
  whoAmI(token: string): Promise<WhoAmI>;
  /** Service role: creates the sign-in; returns its id. Throws HttpError(409, 'EMAIL_TAKEN') for duplicates. */
  createAuthUser(u: { email: string; password: string; name: string; phone: string }): Promise<string>;
  deleteAuthUser(id: string): Promise<void>;
  /** Service role. */
  promote(userId: string, roleId: string, createdBy: string): Promise<unknown>;
  /** Runs as the caller (admin): the manager list, used to confirm a target really is a manager. */
  listManagerIds(token: string): Promise<string[]>;
  setBlocked(token: string, id: string, blocked: boolean, reason: string): Promise<unknown>;
  /** Service role: sign-in level ban so refresh tokens stop working too. */
  setBanned(id: string, banned: boolean): Promise<void>;
  setPassword(id: string, password: string): Promise<void>;
  /** Service role: the archived manager's details (throws MANAGER_NOT_FOUND / MANAGER_ALREADY_RESTORED). */
  getDeletedManager(deletedId: string): Promise<{ id: string; name: string; email: string; phone: string; roleName: string | null; roleId: string | null }>;
  markRestored(deletedId: string, newUserId: string, adminId: string, remarks: string): Promise<void>;
  /** Runs as the caller: the database itself enforces the customers.suspend permission. */
  setCustomerSuspended(token: string, id: string, suspended: boolean, remarks: string): Promise<unknown>;
}

/** A failure with a safe, user-facing message. */
export class HttpError extends Error {
  constructor(public status: number, public code: string, message: string) {
    super(message);
  }
}

export type FetchFn = (input: string, init?: RequestInit) => Promise<Response>;
