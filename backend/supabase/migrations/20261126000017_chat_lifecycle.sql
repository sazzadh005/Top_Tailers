-- Migration 17: chat lifecycle.
--   * A chat is closed by the SERVER when BOTH the customer and the officer have been inactive for the
--     configured time (app_settings.chat_inactivity_seconds, default 180 s) - never by a browser timer,
--     so several tabs/devices cannot disagree. Closing archives and deletes the active rows in ONE
--     transaction under a row lock => exactly once, nothing lost.
--   * A closed chat is never reopened: chat_start always creates a brand-new session once the old one is gone.
--   * Customers have no chat history; officers need chat.history; reporting/export is admin only.
set check_function_bodies = off;

alter table public.chat_sessions add column if not exists last_officer_activity_at timestamptz;

-- history rows are immutable, so old rows keep close_reason NULL and report their closed_by_role instead
alter table public.chat_history_sessions add column if not exists close_reason text;
alter table public.chat_history_sessions drop constraint if exists chat_history_sessions_closed_by_role_check;
alter table public.chat_history_sessions add constraint chat_history_sessions_closed_by_role_check
  check (closed_by_role in ('customer', 'officer', 'admin', 'system'));
alter table public.chat_history_sessions add constraint chat_history_sessions_close_reason_check
  check (close_reason is null or close_reason in ('customer', 'officer', 'admin', 'inactivity'));
create index if not exists chat_history_sessions_reason_idx on public.chat_history_sessions (close_reason, closed_at desc);
create index if not exists chat_sessions_last_message_idx on public.chat_sessions (last_message_at);

insert into public.permissions(key, label, description) values
  ('chat.history', 'View chat history', 'Read archived (closed) support chats.')
on conflict (key) do nothing;
update public.manager_roles set permissions = (select array_agg(key order by key) from public.permissions)
 where name = 'Senior Manager' and is_system;

create or replace function public.chat_last_activity(s public.chat_sessions) returns timestamptz
language sql immutable as $$
  select greatest(s.last_customer_activity_at, coalesce(s.last_officer_activity_at, s.created_at))
$$;

-- ===== the one place a chat is archived =====
create or replace function public.chat_close_core(p_session uuid, p_actor uuid, p_role text, p_reason text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s public.chat_sessions%rowtype; v_n integer; v_moved integer;
begin
  select * into s from public.chat_sessions where id = p_session for update;
  if not found then
    return jsonb_build_object('id', p_session, 'closed', true, 'alreadyClosed', true);
  end if;
  select count(*) into v_n from public.chat_messages where session_id = s.id;
  insert into public.chat_history_sessions(id, customer_id, assigned_officer, started_at, closed_by, closed_by_role, close_reason, message_count)
  values (s.id, s.customer_id, s.assigned_officer, s.created_at, p_actor, p_role, p_reason, v_n);
  insert into public.chat_history_messages(id, session_id, sender_id, sender_role, ciphertext, key_version, created_at)
  select m.id, m.session_id, m.sender_id, m.sender_role, m.ciphertext, m.key_version, m.created_at
    from public.chat_messages m where m.session_id = s.id;
  get diagnostics v_moved = row_count;
  if v_moved <> v_n then
    raise exception 'Chat archive was incomplete; nothing was changed.' using errcode = 'P0001', hint = 'CHAT_ARCHIVE_FAILED';
  end if;
  delete from public.chat_messages where session_id = s.id;
  delete from public.chat_sessions where id = s.id;
  if p_reason = 'inactivity' then
    perform public.notify(s.customer_id, 'Support chat ended', 'Your support chat ended after a period of inactivity. You can start a new one any time.');
  elsif p_role <> 'customer' then
    perform public.notify(s.customer_id, 'Support chat closed', 'Your support chat was closed. You can start a new one any time.');
  end if;
  return jsonb_build_object('id', s.id, 'closed', true, 'alreadyClosed', false, 'messages', v_n, 'reason', p_reason);
end $$;

-- Closes every chat where customer AND officer have both been idle for the configured time.
-- Safe to run from any number of callers at once: rows are locked with SKIP LOCKED and closed exactly once.
create or replace function public.chat_mark_inactive() returns integer
language plpgsql security definer set search_path = public as $$
declare r record; n integer := 0; v jsonb;
begin
  for r in select id from public.chat_sessions s
            where public.chat_last_activity(s) < now() - public.chat_inactivity()
            order by s.created_at for update skip locked loop
    v := public.chat_close_core(r.id, null, 'system', 'inactivity');
    if not (v ->> 'alreadyClosed')::boolean then n := n + 1; end if;
  end loop;
  return n;
end $$;

create or replace function public.chat_session_json(s public.chat_sessions, p_staff boolean) returns jsonb
language sql stable set search_path = public as $$
  select jsonb_build_object('id', s.id, 'connected', s.connected, 'createdAt', s.created_at,
      'lastMessageAt', s.last_message_at, 'hasOfficerReply', s.has_officer_reply,
      'lastActivityAt', public.chat_last_activity(s),
      'inactivitySeconds', extract(epoch from public.chat_inactivity())::int)
  || case when p_staff then jsonb_build_object('customerId', s.customer_id,
        'customerName', (select name from public.profiles where id = s.customer_id),
        'officerName', (select name from public.profiles where id = s.assigned_officer),
        'disconnectedAt', s.disconnected_at)
     else '{}'::jsonb end
$$;

-- ===== customer: a stale chat is closed FIRST, so what remains is genuinely open; otherwise a new session =====
create or replace function public.chat_start() returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_uid uuid := public.require_user(); s public.chat_sessions%rowtype; v_id uuid; v_new boolean; v_name text;
begin
  if not exists (select 1 from public.profiles where id = v_uid and role = 'customer') then
    raise exception 'Only customers can start a support chat.' using errcode = '42501', hint = 'FORBIDDEN';
  end if;
  perform public.check_rate_limit('chat_start', 20, interval '1 hour');
  perform public.chat_mark_inactive();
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

create or replace function public.chat_heartbeat(p_session uuid) returns void
language plpgsql security definer set search_path = public as $$
declare s public.chat_sessions%rowtype;
begin
  perform public.require_user();
  perform public.chat_mark_inactive();
  select * into s from public.chat_sessions where id = p_session and customer_id = auth.uid() for update;
  if not found then
    raise exception 'This chat has ended.' using errcode = 'P0001', hint = 'CHAT_NOT_ACTIVE';
  end if;
  update public.chat_sessions set last_customer_activity_at = now(), connected = true, disconnected_at = null where id = s.id;
end $$;

-- Officer interaction (typing, tapping, replying) keeps the chat open. Merely having the screen open does not.
create function public.chat_officer_heartbeat(p_session uuid) returns void
language plpgsql security definer set search_path = public as $$
declare s public.chat_sessions%rowtype;
begin
  perform public.require_permission('chat.support');
  perform public.chat_mark_inactive();
  select * into s from public.chat_sessions where id = p_session for update;
  if not found then
    raise exception 'This chat has ended.' using errcode = 'P0001', hint = 'CHAT_NOT_ACTIVE';
  end if;
  update public.chat_sessions set last_officer_activity_at = now() where id = s.id;
end $$;

create or replace function public.chat_prepare_send(p_session uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_uid uuid := public.require_user(); s public.chat_sessions%rowtype;
begin
  perform public.check_rate_limit('chat_send', 60, interval '1 minute');
  perform public.chat_mark_inactive();
  select * into s from public.chat_sessions where id = p_session for update;
  if not found then
    raise exception 'This chat has ended. Start a new chat to continue.' using errcode = 'P0001', hint = 'CHAT_NOT_ACTIVE';
  end if;
  if s.customer_id = v_uid then
    update public.chat_sessions set last_customer_activity_at = now(), connected = true, disconnected_at = null where id = s.id;
    return jsonb_build_object('senderId', v_uid, 'senderRole', 'customer');
  end if;
  perform public.require_permission('chat.support');
  update public.chat_sessions set last_officer_activity_at = now() where id = s.id;
  return jsonb_build_object('senderId', v_uid, 'senderRole', 'officer');
end $$;

create or replace function public.chat_store_message(p_id uuid, p_session uuid, p_sender uuid, p_role text, p_ciphertext text, p_key_version integer) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s public.chat_sessions%rowtype; m public.chat_messages%rowtype;
begin
  select * into s from public.chat_sessions where id = p_session for update;
  if not found then
    -- closed between authorisation and storing: the sender is told, the message is never silently dropped
    raise exception 'This chat has ended. Start a new chat to continue.' using errcode = 'P0001', hint = 'CHAT_NOT_ACTIVE';
  end if;
  if p_role = 'customer' and s.customer_id <> p_sender then
    raise exception 'Not your chat.' using errcode = '42501', hint = 'FORBIDDEN';
  end if;
  insert into public.chat_messages(id, session_id, sender_id, sender_role, ciphertext, key_version)
  values (p_id, p_session, p_sender, p_role, p_ciphertext, p_key_version) returning * into m;
  update public.chat_sessions set last_message_at = m.created_at,
         has_officer_reply = has_officer_reply or p_role = 'officer',
         assigned_officer = case when p_role = 'officer' then coalesce(assigned_officer, p_sender) else assigned_officer end,
         last_customer_activity_at = case when p_role = 'customer' then now() else last_customer_activity_at end,
         last_officer_activity_at = case when p_role = 'officer' then now() else last_officer_activity_at end
   where id = s.id;
  if p_role = 'officer' and not s.connected then
    perform public.notify(s.customer_id, 'Support replied', 'Open the support chat to read the reply.');
  end if;
  return jsonb_build_object('id', m.id, 'createdAt', m.created_at);
end $$;

-- History is for staff with chat.history only; customers never read archived chats.
create or replace function public.chat_authorize_read(p_session uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_uid uuid := public.require_user();
begin
  if exists (select 1 from public.chat_sessions s where s.id = p_session
              and (s.customer_id = v_uid or public.has_permission('chat.support'))) then
    return jsonb_build_object('scope', 'active');
  end if;
  if public.has_permission('chat.history')
     and exists (select 1 from public.chat_history_sessions h where h.id = p_session) then
    return jsonb_build_object('scope', 'history');
  end if;
  raise exception 'Chat not found.' using errcode = 'P0001', hint = 'CHAT_NOT_FOUND';
end $$;

create or replace function public.chat_close(p_session uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_uid uuid := public.require_user(); s public.chat_sessions%rowtype; v_role text;
begin
  select * into s from public.chat_sessions where id = p_session for update;
  if not found then
    -- Already closed (both sides pressed Close, or it timed out): succeed quietly for people involved.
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
  return public.chat_close_core(s.id, v_uid, v_role, v_role);
end $$;

create or replace function public.chat_history_list(p_limit integer default 50, p_offset integer default 0) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform public.require_permission('chat.history');
  return coalesce((select jsonb_agg(jsonb_build_object('id', h.id, 'startedAt', h.started_at, 'closedAt', h.closed_at,
        'closedByRole', h.closed_by_role, 'closeReason', coalesce(h.close_reason, h.closed_by_role),
        'messageCount', h.message_count, 'customerId', h.customer_id,
        'customerName', (select name from public.profiles where id = h.customer_id),
        'officerName', (select name from public.profiles where id = h.assigned_officer))
        order by h.closed_at desc)
    from (select * from public.chat_history_sessions x order by x.closed_at desc
           limit least(greatest(p_limit, 1), 200) offset greatest(p_offset, 0)) h), '[]'::jsonb);
end $$;

-- ===== admin: reporting =====
create function public.chat_report_query(p jsonb, p_limit integer, p_offset integer) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_from date := nullif(p ->> 'from', '')::date;
  v_to date := nullif(p ->> 'to', '')::date;
  v_search text := nullif(btrim(coalesce(p ->> 'search', '')), '');
  v_reason text := nullif(p ->> 'reason', '');
  v_min integer := nullif(p ->> 'minSeconds', '')::integer;
  v_max integer := nullif(p ->> 'maxSeconds', '')::integer;
  v_start timestamptz; v_end timestamptz; v_like text;
begin
  if v_from is not null and v_to is not null and v_from > v_to then
    raise exception 'The start date must be before the end date.' using errcode = 'P0001', hint = 'FILTER_INVALID';
  end if;
  if v_reason is not null and v_reason not in ('customer', 'officer', 'admin', 'inactivity') then
    raise exception 'Unknown termination reason.' using errcode = 'P0001', hint = 'FILTER_INVALID';
  end if;
  if v_min is not null and v_max is not null and v_min > v_max then
    raise exception 'Minimum duration must not exceed the maximum.' using errcode = 'P0001', hint = 'FILTER_INVALID';
  end if;
  if char_length(coalesce(v_search, '')) > 80 then
    raise exception 'Search text is too long.' using errcode = 'P0001', hint = 'FILTER_INVALID';
  end if;
  if v_from is not null then v_start := v_from::timestamp at time zone 'Asia/Dhaka'; end if;
  if v_to is not null then v_end := (v_to + 1)::timestamp at time zone 'Asia/Dhaka'; end if;
  v_like := case when v_search is null then null
                 else '%' || replace(replace(replace(lower(v_search), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;

  return (
    with f as materialized (
      select h.*, c.name as c_name, c.email as c_email, c.phone as c_phone, o.name as o_name,
             coalesce(h.close_reason, h.closed_by_role) as reason,
             greatest(0, extract(epoch from h.closed_at - h.started_at))::int as dur
        from public.chat_history_sessions h
        left join public.profiles c on c.id = h.customer_id
        left join public.profiles o on o.id = h.assigned_officer
       where (v_start is null or h.closed_at >= v_start) and (v_end is null or h.closed_at < v_end)
         and (v_reason is null or coalesce(h.close_reason, h.closed_by_role) = v_reason)
         and (v_min is null or extract(epoch from h.closed_at - h.started_at) >= v_min)
         and (v_max is null or extract(epoch from h.closed_at - h.started_at) <= v_max)
         and (v_like is null or lower(c.name) like v_like escape '\' or lower(c.email) like v_like escape '\'
              or c.phone like v_like escape '\' or lower(coalesce(o.name, '')) like v_like escape '\')
    )
    select jsonb_build_object(
      'items', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'customerName', x.c_name, 'customerEmail', x.c_email,
          'customerPhone', x.c_phone, 'officerName', x.o_name, 'startedAt', x.started_at, 'closedAt', x.closed_at,
          'durationSeconds', x.dur, 'messageCount', x.message_count, 'closeReason', x.reason,
          'closedByName', (select name from public.profiles where id = x.closed_by)) order by x.closed_at desc)
        from (select * from f order by closed_at desc limit p_limit offset p_offset) x), '[]'::jsonb),
      'summary', jsonb_build_object('total', (select count(*) from f),
          'avgDurationSeconds', coalesce((select round(avg(dur))::int from f), 0),
          'totalMessages', coalesce((select sum(message_count) from f), 0),
          'byReason', coalesce((select jsonb_object_agg(reason, n) from (select reason, count(*) n from f group by reason) z), '{}'::jsonb))));
end $$;

create function public.admin_chat_report(p jsonb default '{}'::jsonb, p_limit integer default 50, p_offset integer default 0) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.require_admin();
  return public.chat_report_query(coalesce(p, '{}'::jsonb), least(greatest(coalesce(p_limit, 50), 1), 200), greatest(coalesce(p_offset, 0), 0));
end $$;

-- Metadata export (no message text): up to 5000 rows, flagged when truncated.
create function public.admin_chat_export(p jsonb default '{}'::jsonb) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r jsonb;
begin
  perform public.require_admin();
  r := public.chat_report_query(coalesce(p, '{}'::jsonb), 5000, 0);
  return r || jsonb_build_object('truncated', (r -> 'summary' ->> 'total')::int > 5000);
end $$;

create function public.admin_get_chat_settings() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.require_admin();
  return jsonb_build_object('inactivitySeconds', extract(epoch from public.chat_inactivity())::int);
end $$;

create function public.admin_set_chat_inactivity(p_seconds integer) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform public.require_admin();
  if p_seconds is null or p_seconds not between 30 and 3600 then
    raise exception 'Choose between 30 and 3600 seconds.' using errcode = 'P0001', hint = 'SETTING_INVALID';
  end if;
  insert into public.app_settings(key, value) values ('chat_inactivity_seconds', p_seconds::text)
  on conflict (key) do update set value = excluded.value;
  return jsonb_build_object('inactivitySeconds', p_seconds);
end $$;

revoke all on function public.chat_close_core(uuid, uuid, text, text), public.chat_report_query(jsonb, integer, integer),
  public.chat_last_activity(public.chat_sessions) from public, anon, authenticated;
revoke all on function public.chat_officer_heartbeat(uuid), public.admin_chat_report(jsonb, integer, integer),
  public.admin_chat_export(jsonb), public.admin_get_chat_settings(), public.admin_set_chat_inactivity(integer) from public, anon;
grant execute on function public.chat_officer_heartbeat(uuid), public.admin_chat_report(jsonb, integer, integer),
  public.admin_chat_export(jsonb), public.admin_get_chat_settings(), public.admin_set_chat_inactivity(integer) to authenticated;
grant execute on function public.chat_last_activity(public.chat_sessions) to authenticated;
