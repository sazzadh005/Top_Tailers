// Deno-only wiring to Supabase. Not imported by tests (they use fakes or PGlite).
import { createClient } from 'npm:@supabase/supabase-js@2';
import { mapDbError } from './errors.ts';
import { AttemptInfo, AttemptStart, ChatDb, ChatRow, ChatSender, HttpError, ManagersDb, MediaDb, PaymentOutcome, PaymentsDb, VerifiedTransaction, WhoAmI } from './types.ts';

export interface SupabaseEnv { url: string; anonKey: string; serviceKey: string }

export function loadSupabaseEnv(get: (n: string) => string | undefined): SupabaseEnv {
  const need = (n: string) => {
    const v = get(n)?.trim();
    if (!v) throw new Error(`Missing ${n}`);
    return v;
  };
  return { url: need('SUPABASE_URL'), anonKey: need('SUPABASE_ANON_KEY'), serviceKey: need('SUPABASE_SERVICE_ROLE_KEY') };
}

const opts = { auth: { persistSession: false, autoRefreshToken: false } };

export function makeDbs(env: SupabaseEnv): { payments: PaymentsDb; media: MediaDb; chat: ChatDb; managers: ManagersDb } {
  const service = createClient(env.url, env.serviceKey, opts);
  const asUser = (token: string) =>
    createClient(env.url, env.anonKey, { ...opts, global: { headers: { Authorization: `Bearer ${token}` } } });

  async function call<T>(client: ReturnType<typeof createClient>, fn: string, args: Record<string, unknown> = {}): Promise<T> {
    const { data, error } = await client.rpc(fn, args);
    if (error) throw mapDbError(error);
    return data as T;
  }

  const payments: PaymentsDb = {
    startAttempt: (token, orderId, key, gateway) =>
      call<AttemptStart>(asUser(token), 'start_payment_attempt', {
        p_order_id: orderId, p_idempotency_key: key ?? null, p_gateway: gateway ?? 'aamarpay',
      }),
    attachUrl: async (tranId, url) => { await call(service, 'attach_payment_url', { p_tran_id: tranId, p_url: url }); },
    attemptInfo: (tranId) => call<AttemptInfo | null>(service, 'payment_attempt_info', { p_tran_id: tranId }),
    recordResult: (tranId, verified: VerifiedTransaction, store) =>
      call<PaymentOutcome>(service, 'record_payment_result', { p_tran_id: tranId, p_verified: verified, p_expected_store: store }),
    recordCancel: (tranId) => call<PaymentOutcome>(service, 'record_payment_cancel', { p_tran_id: tranId }),
  };

  const media: MediaDb = {
    whoAmI: async (token) => {
      const p = await call<{ id: string; role: string }>(asUser(token), 'my_profile');
      return { id: p.id, role: p.role === 'admin' ? 'admin' : p.role === 'manager' ? 'manager' : 'customer' } as WhoAmI;
    },
    recordTicket: async (publicId, userId) => { await call(service, 'record_upload_ticket', { p_public_id: publicId, p_user: userId }); },
    queueOrphans: () => call<number>(service, 'queue_orphaned_uploads'),
    claimCleanup: (limit) => call<string[]>(service, 'claim_cloudinary_cleanup', { p_limit: limit }),
    completeCleanup: async (ids) => { await call(service, 'complete_cloudinary_cleanup', { p_ids: ids }); },
    failCleanup: async (id, error) => { await call(service, 'fail_cloudinary_cleanup', { p_id: id, p_error: error }); },
  };

  const chat: ChatDb = {
    prepareSend: (token, sessionId) => call<ChatSender>(asUser(token), 'chat_prepare_send', { p_session: sessionId }),
    store: (m) => call<{ id: string; createdAt: string }>(service, 'chat_store_message', {
      p_id: m.id, p_session: m.sessionId, p_sender: m.senderId, p_role: m.senderRole, p_ciphertext: m.ciphertext, p_key_version: m.keyVersion,
    }),
    authorizeRead: async (token, sessionId) => (await call<{ scope: 'active' | 'history' }>(asUser(token), 'chat_authorize_read', { p_session: sessionId })).scope,
    fetch: (sessionId, scope, after, limit) =>
      call<ChatRow[]>(service, 'chat_fetch_messages', { p_session: sessionId, p_scope: scope, p_after: after, p_limit: limit }),
  };

  const managers: ManagersDb = {
    whoAmI: media.whoAmI,
    createAuthUser: async (u) => {
      const { data, error } = await service.auth.admin.createUser({
        email: u.email, password: u.password, email_confirm: true,
        user_metadata: { name: u.name, phone: u.phone },
      });
      if (error || !data.user) {
        const msg = error?.message ?? '';
        // Keep the real cause in the function logs: a generic 500 hides misconfiguration (wrong service key, trigger failure).
        console.error('createUser failed', { status: (error as { status?: number } | null)?.status, code: (error as { code?: string } | null)?.code, msg });
        if (/already|registered|exists|duplicate/i.test(msg)) throw new HttpError(409, 'EMAIL_TAKEN', 'That email is already registered.');
        if (/phone|mobile/i.test(msg)) throw new HttpError(400, 'MANAGER_INVALID', 'Enter a valid mobile number (e.g. 01712345678).');
        if (/weak|password/i.test(msg)) throw new HttpError(400, 'MANAGER_INVALID', 'That password was not accepted. Choose a stronger one.');
        if (/invalid.*email|email.*invalid/i.test(msg)) throw new HttpError(400, 'MANAGER_INVALID', 'Enter a valid email address.');
        if (/rate|too many/i.test(msg)) throw new HttpError(429, 'RATE_LIMITED', 'Too many attempts. Please wait a minute and try again.');
        if (/not allowed|forbidden|invalid api key|jwt|service.?role/i.test(msg)) {
          throw new HttpError(500, 'SERVER_CONFIG', 'The server is not allowed to create accounts. Check SUPABASE_SERVICE_ROLE_KEY for the admin-managers function.');
        }
        if (/database error/i.test(msg)) {
          throw new HttpError(500, 'ACCOUNT_SETUP_FAILED', 'The account could not be set up (database error while creating the profile). Check the function logs and that all migrations are applied.');
        }
        throw new HttpError(500, 'INTERNAL', 'Something went wrong. Please try again.');
      }
      return data.user.id;
    },
    deleteAuthUser: async (id) => { await service.auth.admin.deleteUser(id); },
    promote: (userId, roleId, createdBy) => call(service, 'admin_promote_manager', { p_user: userId, p_role: roleId, p_created_by: createdBy }),
    listManagerIds: async (token) => (await call<{ id: string }[]>(asUser(token), 'admin_list_managers')).map((m) => m.id),
    setBlocked: (token, id, blocked, reason) => call(asUser(token), 'admin_set_manager_blocked', { p_manager: id, p_blocked: blocked, p_reason: reason }),
    setBanned: async (id, banned) => {
      const { error } = await service.auth.admin.updateUserById(id, { ban_duration: banned ? '876000h' : 'none' });
      if (error) throw new HttpError(500, 'INTERNAL', 'Something went wrong. Please try again.');
    },
    getDeletedManager: (deletedId) => call(service, 'admin_get_deleted_manager', { p_deleted: deletedId }),
    markRestored: async (deletedId, newUserId, adminId, remarks) => {
      await call(service, 'admin_mark_manager_restored', { p_deleted: deletedId, p_new_user: newUserId, p_admin: adminId, p_remarks: remarks });
    },
    setCustomerSuspended: (token, id, suspended, remarks) =>
      call(asUser(token), 'admin_set_customer_suspended', { p_customer: id, p_suspended: suspended, p_remarks: remarks }),
    setPassword: async (id, password) => {
      const { error } = await service.auth.admin.updateUserById(id, { password });
      if (error) throw new HttpError(400, 'MANAGER_INVALID', 'That password was not accepted. Choose a stronger one.');
    },
  };
  return { payments, media, chat, managers };
}
