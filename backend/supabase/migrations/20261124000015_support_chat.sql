-- Customer support live chat.
--
--   * Message text is encrypted by the `chat` Edge Function with AES-256-GCM BEFORE it reaches the
--     database. The database only ever stores ciphertext (and never holds a key), so a database
--     dump, a Realtime event or a stray SELECT reveals nothing readable. The Edge Function
--     decrypts for authorised participants only.
--   * Active chats (chat_sessions / chat_messages) are separate from history
--     (chat_history_sessions / chat_history_messages). Closing archives the whole conversation
--     in ONE transaction, keeping every message's original id, sender and timestamp.
--   * A customer who is inactive for 180 s is disconnected (not closed) and can resume;
--     a chat stays active until the customer or an officer closes it.
set check_function_bodies = off;

insert into public.app_settings(key, value) values ('chat_inactivity_seconds', '180') on conflict (key) do nothing;

create table public.chat_sessions (
  id uuid primary key default gen_random_uuid(),
  customer_id uuid not null references public.profiles (id) on delete restrict,
  assigned_officer uuid references public.profiles (id),
  connected boolean not null default true,
  last_customer_activity_at timestamptz not null default now(),
  disconnected_at timestamptz,
  last_message_at timestamptz,
  has_officer_reply boolean not null default false,
  created_at timestamptz not null default now()
);
-- Only ACTIVE sessions live here (closing moves them to history), so one per customer.
create unique index chat_sessions_one_active_per_customer on public.chat_sessions (customer_id);
create index chat_sessions_activity_idx on public.chat_sessions (last_customer_activity_at) where connected;

create table public.chat_messages (
  id uuid primary key,
  session_id uuid not null references public.chat_sessions (id) on delete restrict,
  sender_id uuid not null references public.profiles (id),
  sender_role text not null check (sender_role in ('customer', 'officer')),
  ciphertext text not null check (char_length(ciphertext) between 20 and 20000),
  key_version integer not null default 1,
  created_at timestamptz not null default clock_timestamp()      -- real send time, even inside a longer transaction
);
create index chat_messages_session_idx on public.chat_messages (session_id, created_at, id);

create table public.chat_history_sessions (
  id uuid primary key,
  customer_id uuid not null references public.profiles (id) on delete restrict,
  assigned_officer uuid references public.profiles (id),
  started_at timestamptz not null,
  closed_at timestamptz not null default now(),
  closed_by uuid references public.profiles (id),
  closed_by_role text not null check (closed_by_role in ('customer', 'officer', 'admin')),
  message_count integer not null
);
create index chat_history_sessions_customer_idx on public.chat_history_sessions (customer_id, closed_at desc);
create index chat_history_sessions_closed_idx on public.chat_history_sessions (closed_at desc);

create table public.chat_history_messages (
  id uuid primary key,
  session_id uuid not null references public.chat_history_sessions (id) on delete restrict,
  sender_id uuid not null references public.profiles (id),
  sender_role text not null,
  ciphertext text not null,
  key_version integer not null,
  created_at timestamptz not null,           -- the ORIGINAL send time
  archived_at timestamptz not null default now()
);
create index chat_history_messages_session_idx on public.chat_history_messages (session_id, created_at, id);

create trigger chat_messages_immutable before update on public.chat_messages
  for each row execute function public.forbid_mutation();
create trigger chat_history_sessions_immutable before update or delete on public.chat_history_sessions
  for each row execute function public.forbid_mutation();
create trigger chat_history_messages_immutable before update or delete on public.chat_history_messages
  for each row execute function public.forbid_mutation();

alter table public.chat_sessions enable row level security;
alter table public.chat_messages enable row level security;
alter table public.chat_history_sessions enable row level security;
alter table public.chat_history_messages enable row level security;

create policy chat_sessions_select on public.chat_sessions for select to authenticated
  using (customer_id = auth.uid() or public.has_permission('chat.support'));
create policy chat_messages_select on public.chat_messages for select to authenticated
  using (exists (select 1 from public.chat_sessions s where s.id = session_id
                  and (s.customer_id = auth.uid() or public.has_permission('chat.support'))));
-- History: no direct client access at all; it is read through the Edge Function after authorisation.

revoke all on public.chat_sessions, public.chat_messages, public.chat_history_sessions, public.chat_history_messages
  from public, anon, authenticated;
grant all on public.chat_sessions, public.chat_messages, public.chat_history_sessions, public.chat_history_messages to service_role;
-- Ciphertext only: Realtime needs SELECT to announce new rows; the text itself is unreadable without the Edge key.
grant select on public.chat_sessions, public.chat_messages to authenticated;

-- Realtime (Supabase): announce new messages and session changes to the participants (RLS still applies).
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    alter publication supabase_realtime add table public.chat_messages, public.chat_sessions;
  end if;
exception when others then
  raise notice 'realtime publication not updated: %', sqlerrm;
end $$;

-- ===== helpers =====
create function public.chat_inactivity() returns interval
language sql stable set search_path = public as $$
  select make_interval(secs => coalesce((select value::integer from public.app_settings where key = 'chat_inactivity_seconds'), 180))
$$;

-- Disconnects customers who have been inactive too long. The chat itself stays ACTIVE and resumable.
create function public.chat_mark_inactive() returns integer
language plpgsql security definer set search_path = public as $$
declare n integer;
begin
  update public.chat_sessions set connected = false, disconnected_at = now()
   where connected and last_customer_activity_at < now() - public.chat_inactivity();
  get diagnostics n = row_count;
  return n;
end $$;

create function public.chat_session_json(s public.chat_sessions, p_staff boolean) returns jsonb
language sql stable set search_path = public as $$
  select jsonb_build_object('id', s.id, 'connected', s.connected, 'createdAt', s.created_at,
      'lastMessageAt', s.last_message_at, 'hasOfficerReply', s.has_officer_reply,
      'inactivitySeconds', extract(epoch from public.chat_inactivity())::int)
  || case when p_staff then jsonb_build_object('customerId', s.customer_id,
        'customerName', (select name from public.profiles where id = s.customer_id),
        'officerName', (select name from public.profiles where id = s.assigned_officer),
        'disconnectedAt', s.disconnected_at)
     else '{}'::jsonb end
$$;

-- ===== customer: start or resume =====
create function public.chat_start() returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_uid uuid := public.require_user(); s public.chat_sessions%rowtype; v_id uuid; v_new boolean; v_name text;
begin
  if not exists (select 1 from public.profiles where id = v_uid and role = 'customer') then
    raise exception 'Only customers can start a support chat.' using errcode = '42501', hint = 'FORBIDDEN';
  end if;
  perform public.check_rate_limit('chat_start', 20, interval '1 hour');
  -- One active chat per customer: an existing one is RESUMED (and reconnected), otherwise a new session starts.
  insert into public.chat_sessions(customer_id) values (v_uid)
  on conflict (customer_id) do update set connected = true, disconnected_at = null, last_customer_activity_at = now()
  returning id, (xmax = 0) into v_id, v_new;
  select * into s from public.chat_sessions where id = v_id;
  if v_new then
    select name into v_name from public.profiles where id = v_uid;
    perform public.notify_permission_holders('chat.support', 'New support chat', v_name || ' is waiting for support.');
  end if;
  return public.chat_session_json(s, false) || jsonb_build_object('resumed', not v_new);
end $$;

-- The customer's current active chat, if any (does not reconnect it).
create function public.chat_my_active() returns jsonb
language plpgsql security definer set search_path = public as $$
declare s public.chat_sessions%rowtype;
begin
  perform public.require_user();
  perform public.chat_mark_inactive();
  select * into s from public.chat_sessions where customer_id = auth.uid();
  if not found then return null; end if;
  return public.chat_session_json(s, false);
end $$;

-- Called on genuine customer interaction only (typing, tapping, sending). Not a background ping.
create function public.chat_heartbeat(p_session uuid) returns void
language plpgsql security definer set search_path = public as $$
declare s public.chat_sessions%rowtype;
begin
  perform public.require_user();
  perform public.chat_mark_inactive();
  select * into s from public.chat_sessions where id = p_session and customer_id = auth.uid() for update;
  if not found then
    raise exception 'This chat is no longer active.' using errcode = 'P0001', hint = 'CHAT_NOT_ACTIVE';
  end if;
  if not s.connected then
    raise exception 'You were disconnected after being inactive. Resume the chat to continue.' using errcode = 'P0001', hint = 'CHAT_DISCONNECTED';
  end if;
  update public.chat_sessions set last_customer_activity_at = now() where id = s.id;
end $$;

create function public.chat_disconnect(p_session uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public.require_user();
  update public.chat_sessions set connected = false, disconnected_at = coalesce(disconnected_at, now())
   where id = p_session and customer_id = auth.uid() and connected;
end $$;

-- ===== officers =====
create function public.chat_list_sessions() returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform public.require_permission('chat.support');
  perform public.chat_mark_inactive();
  return coalesce((select jsonb_agg(public.chat_session_json(s, true)
      order by s.has_officer_reply, coalesce(s.last_message_at, s.created_at) desc) from public.chat_sessions s), '[]'::jsonb);
end $$;

-- ===== sending (two steps: authorise as the user, then the Edge Function stores the ciphertext) =====
create function public.chat_prepare_send(p_session uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_uid uuid := public.require_user(); s public.chat_sessions%rowtype;
begin
  perform public.check_rate_limit('chat_send', 60, interval '1 minute');
  perform public.chat_mark_inactive();
  select * into s from public.chat_sessions where id = p_session for update;
  if not found then
    raise exception 'This chat is no longer active.' using errcode = 'P0001', hint = 'CHAT_NOT_ACTIVE';
  end if;
  if s.customer_id = v_uid then
    if not s.connected then
      raise exception 'You were disconnected after being inactive. Resume the chat to continue.' using errcode = 'P0001', hint = 'CHAT_DISCONNECTED';
    end if;
    update public.chat_sessions set last_customer_activity_at = now() where id = s.id;
    return jsonb_build_object('senderId', v_uid, 'senderRole', 'customer');
  end if;
  perform public.require_permission('chat.support');
  return jsonb_build_object('senderId', v_uid, 'senderRole', 'officer');
end $$;

-- Service role only (Edge Function): stores the already-encrypted message.
create function public.chat_store_message(p_id uuid, p_session uuid, p_sender uuid, p_role text, p_ciphertext text, p_key_version integer) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s public.chat_sessions%rowtype; m public.chat_messages%rowtype;
begin
  select * into s from public.chat_sessions where id = p_session for update;
  if not found then
    raise exception 'This chat is no longer active.' using errcode = 'P0001', hint = 'CHAT_NOT_ACTIVE';
  end if;
  if p_role = 'customer' and s.customer_id <> p_sender then
    raise exception 'Not your chat.' using errcode = '42501', hint = 'FORBIDDEN';
  end if;
  insert into public.chat_messages(id, session_id, sender_id, sender_role, ciphertext, key_version)
  values (p_id, p_session, p_sender, p_role, p_ciphertext, p_key_version) returning * into m;
  update public.chat_sessions set last_message_at = m.created_at,
         has_officer_reply = has_officer_reply or p_role = 'officer',
         assigned_officer = case when p_role = 'officer' then coalesce(assigned_officer, p_sender) else assigned_officer end
   where id = s.id;
  if p_role = 'officer' and not s.connected then
    perform public.notify(s.customer_id, 'Support replied', 'Open the support chat to read the reply and continue.');
  end if;
  return jsonb_build_object('id', m.id, 'createdAt', m.created_at);
end $$;

-- ===== reading =====
-- Step 1 (as the user): may this person read this chat, and is it active or history?
create function public.chat_authorize_read(p_session uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_uid uuid := public.require_user(); v_staff boolean := public.has_permission('chat.support');
begin
  if exists (select 1 from public.chat_sessions s where s.id = p_session and (s.customer_id = v_uid or v_staff)) then
    return jsonb_build_object('scope', 'active');
  end if;
  if exists (select 1 from public.chat_history_sessions h where h.id = p_session and (h.customer_id = v_uid or v_staff)) then
    return jsonb_build_object('scope', 'history');
  end if;
  raise exception 'Chat not found.' using errcode = 'P0001', hint = 'CHAT_NOT_FOUND';
end $$;

-- Step 2 (service role): the ciphertext rows, oldest first, from the right place.
-- p_after is INCLUSIVE (the client drops ids it already has), so two messages with the same timestamp are never skipped.
create function public.chat_fetch_messages(p_session uuid, p_scope text, p_after timestamptz default null, p_limit integer default 200) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if p_scope = 'history' then
    return coalesce((select jsonb_agg(row_to_json(x)::jsonb order by x."createdAt", x.id) from (
      select m.id, m.sender_id as "senderId", m.sender_role as "senderRole", pr.name as "senderName",
             m.ciphertext, m.key_version as "keyVersion", m.created_at as "createdAt"
        from public.chat_history_messages m join public.profiles pr on pr.id = m.sender_id
       where m.session_id = p_session and (p_after is null or m.created_at >= p_after)
       order by m.created_at, m.id limit least(greatest(p_limit, 1), 500)) x), '[]'::jsonb);
  end if;
  return coalesce((select jsonb_agg(row_to_json(x)::jsonb order by x."createdAt", x.id) from (
    select m.id, m.sender_id as "senderId", m.sender_role as "senderRole", pr.name as "senderName",
           m.ciphertext, m.key_version as "keyVersion", m.created_at as "createdAt"
      from public.chat_messages m join public.profiles pr on pr.id = m.sender_id
     where m.session_id = p_session and (p_after is null or m.created_at >= p_after)
     order by m.created_at, m.id limit least(greatest(p_limit, 1), 500)) x), '[]'::jsonb);
end $$;

-- ===== closing = archiving, atomically and idempotently =====
create function public.chat_close(p_session uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := public.require_user(); s public.chat_sessions%rowtype; v_role text; v_n integer; v_moved integer;
begin
  select * into s from public.chat_sessions where id = p_session for update;
  if not found then
    -- Already closed (e.g. both sides pressed Close): succeed quietly for people allowed to see it.
    if exists (select 1 from public.chat_history_sessions h where h.id = p_session
                and (h.customer_id = v_uid or public.has_permission('chat.support'))) then
      return jsonb_build_object('id', p_session, 'closed', true, 'alreadyClosed', true);
    end if;
    raise exception 'Chat not found.' using errcode = 'P0001', hint = 'CHAT_NOT_FOUND';
  end if;
  if s.customer_id = v_uid then
    v_role := 'customer';
  else
    perform public.require_permission('chat.support');
    v_role := case when public.is_admin() then 'admin' else 'officer' end;
  end if;

  select count(*) into v_n from public.chat_messages where session_id = s.id;
  insert into public.chat_history_sessions(id, customer_id, assigned_officer, started_at, closed_by, closed_by_role, message_count)
  values (s.id, s.customer_id, s.assigned_officer, s.created_at, v_uid, v_role, v_n);
  insert into public.chat_history_messages(id, session_id, sender_id, sender_role, ciphertext, key_version, created_at)
  select m.id, m.session_id, m.sender_id, m.sender_role, m.ciphertext, m.key_version, m.created_at
    from public.chat_messages m where m.session_id = s.id;
  get diagnostics v_moved = row_count;
  if v_moved <> v_n then
    raise exception 'Chat archive was incomplete; nothing was changed.' using errcode = 'P0001', hint = 'CHAT_ARCHIVE_FAILED';
  end if;
  delete from public.chat_messages where session_id = s.id;
  delete from public.chat_sessions where id = s.id;

  if v_role <> 'customer' then
    perform public.notify(s.customer_id, 'Support chat closed', 'Your support chat was closed. You can start a new one any time.');
  end if;
  return jsonb_build_object('id', s.id, 'closed', true, 'alreadyClosed', false, 'messages', v_n);
end $$;

-- ===== history lists =====
create function public.chat_history_list(p_limit integer default 50, p_offset integer default 0) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_uid uuid := public.require_user(); v_staff boolean := public.has_permission('chat.support');
begin
  return coalesce((select jsonb_agg(jsonb_build_object('id', h.id, 'startedAt', h.started_at, 'closedAt', h.closed_at,
        'closedByRole', h.closed_by_role, 'messageCount', h.message_count)
        || case when v_staff then jsonb_build_object('customerId', h.customer_id,
             'customerName', (select name from public.profiles where id = h.customer_id),
             'officerName', (select name from public.profiles where id = h.assigned_officer)) else '{}'::jsonb end
        order by h.closed_at desc)
    from (select * from public.chat_history_sessions x where v_staff or x.customer_id = v_uid
           order by x.closed_at desc limit least(greatest(p_limit, 1), 200) offset greatest(p_offset, 0)) h), '[]'::jsonb);
end $$;

-- ===== privileges =====
revoke execute on function public.chat_inactivity(), public.chat_mark_inactive(), public.chat_session_json(public.chat_sessions, boolean),
  public.chat_start(), public.chat_my_active(), public.chat_heartbeat(uuid), public.chat_disconnect(uuid), public.chat_list_sessions(),
  public.chat_prepare_send(uuid), public.chat_store_message(uuid, uuid, uuid, text, text, integer), public.chat_authorize_read(uuid),
  public.chat_fetch_messages(uuid, text, timestamptz, integer), public.chat_close(uuid), public.chat_history_list(integer, integer)
  from public, anon, authenticated;
grant execute on function public.chat_start(), public.chat_my_active(), public.chat_heartbeat(uuid), public.chat_disconnect(uuid),
  public.chat_list_sessions(), public.chat_prepare_send(uuid), public.chat_authorize_read(uuid), public.chat_close(uuid),
  public.chat_history_list(integer, integer) to authenticated;
grant execute on function public.chat_mark_inactive(), public.chat_store_message(uuid, uuid, uuid, text, text, integer),
  public.chat_fetch_messages(uuid, text, timestamptz, integer) to service_role;

-- Disconnect idle customers every minute when pg_cron is available (the RPCs also sweep lazily).
do $$
begin
  if exists (select 1 from pg_available_extensions where name = 'pg_cron') then
    create extension if not exists pg_cron;
    perform cron.schedule('chat-inactivity', '* * * * *', 'select public.chat_mark_inactive()');
  end if;
exception when others then
  raise notice 'pg_cron not scheduled: %', sqlerrm;
end $$;
