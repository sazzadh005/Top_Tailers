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
        if (/already|registered|exists/i.test(error?.message ?? '')) throw new HttpError(409, 'EMAIL_TAKEN', 'That email is already registered.');
        if (/phone|mobile/i.test(error?.message ?? '')) throw new HttpError(400, 'MANAGER_INVALID', 'Enter a valid mobile number (e.g. 01712345678).');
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
    setPassword: async (id, password) => {
      const { error } = await service.auth.admin.updateUserById(id, { password });
      if (error) throw new HttpError(400, 'MANAGER_INVALID', 'That password was not accepted. Choose a stronger one.');
    },
  };
  return { payments, media, chat, managers };
}
