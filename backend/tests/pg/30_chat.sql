-- Support chat: sessions, resume, inactivity, access control, encrypted storage, archive on close.
do $$
declare
  admin uuid; rahim uuid; nusrat uuid; mgr1 uuid; mgr2 uuid; mgr3 uuid;
  j jsonb; s1 uuid; s2 uuid; m1 uuid := gen_random_uuid(); m2 uuid := gen_random_uuid(); m3 uuid := gen_random_uuid();
  ct1 text := 'AAAA-ciphertext-1-' || md5('one'); ct2 text := 'AAAA-ciphertext-2-' || md5('two'); ct3 text := 'AAAA-ciphertext-3-' || md5('three');
  n int; msgs jsonb; created timestamptz; hist uuid;
begin
  perform t.seed_people();
  admin := t.person('admin'); rahim := t.person('rahim'); nusrat := t.person('nusrat');
  mgr1 := t.person('mgr1'); mgr2 := t.person('mgr2'); mgr3 := t.person('mgr3');
  perform t.seed_managers();

  ------------------------------------------------------------ starting
  perform t.as_anon();
  perform t.fails('select public.chat_start()', 'permission denied');
  perform t.reset();
  perform t.as_user(mgr1);
  perform t.fails('select public.chat_start()', 'Only customers');
  perform t.reset();
  perform t.as_user(rahim);
  j := public.chat_start();
  perform t.reset();
  s1 := (j ->> 'id')::uuid;
  perform t.eq('new session', (j ->> 'resumed')::boolean, false);
  perform t.eq('inactivity policy is 180 s', (j ->> 'inactivitySeconds')::int, 180);
  perform t.eq('officers with chat.support are notified', (select count(*) from public.notifications where user_id in (mgr1, mgr2) and title = 'New support chat')::int, 2);
  perform t.eq('managers without chat.support are not', (select count(*) from public.notifications where user_id = mgr3 and title = 'New support chat')::int, 0);
  perform t.as_user(rahim);
  j := public.chat_start();
  perform t.reset();
  perform t.eq('starting again resumes the SAME session', (j ->> 'id')::uuid, s1);
  perform t.eq('flagged as resumed', (j ->> 'resumed')::boolean, true);
  perform t.eq('still one active session', (select count(*) from public.chat_sessions)::int, 1);
  perform t.eq('no duplicate notification', (select count(*) from public.notifications where user_id = mgr1 and title = 'New support chat')::int, 1);

  ------------------------------------------------------------ who can see / use it
  perform t.as_user(mgr2);
  perform t.eq('officer sees the waiting chat', jsonb_array_length(public.chat_list_sessions()), 1);
  perform t.reset();
  perform t.as_user(mgr3);
  perform t.fails('select public.chat_list_sessions()', 'permission');
  perform t.fails(format('select public.chat_prepare_send(%L)', s1), 'permission');
  perform t.fails(format('select public.chat_authorize_read(%L)', s1), 'Chat not found');
  perform t.fails(format('select public.chat_close(%L)', s1), 'permission');
  perform t.reset();
  perform t.as_user(nusrat);
  perform t.fails('select public.chat_list_sessions()', 'permission');
  perform t.fails(format('select public.chat_prepare_send(%L)', s1), 'permission');
  perform t.fails(format('select public.chat_authorize_read(%L)', s1), 'Chat not found');
  perform t.fails(format('select public.chat_close(%L)', s1), 'permission');
  perform t.fails(format('select public.chat_heartbeat(%L)', s1), 'has ended');
  perform t.eq('another customer sees no sessions directly', (select count(*) from public.chat_sessions)::int, 0);
  perform t.reset();

  ------------------------------------------------------------ messages (ciphertext only)
  perform t.as_user(rahim);
  perform t.eq('customer may send', public.chat_prepare_send(s1) ->> 'senderRole', 'customer');
  perform t.reset();
  perform t.as_user(rahim);   -- clients can never write ciphertext themselves; only the Edge Function (service role) can
  perform t.fails(format('select public.chat_store_message(%L, %L, %L, %L, %L, 1)', m1, s1, rahim, 'customer', ct1), 'permission denied');
  perform t.reset();
  perform t.as_service();
  perform t.fails(format('select public.chat_store_message(%L, %L, %L, %L, %L, 1)', m1, s1, nusrat, 'customer', ct1), 'Not your chat');
  perform t.fails(format('select public.chat_store_message(%L, %L, %L, %L, %L, 1)', m1, s1, rahim, 'customer', 'short'), 'check');
  perform t.fails(format('select public.chat_store_message(%L, %L, %L, %L, %L, 1)', m1, gen_random_uuid(), rahim, 'customer', ct1), 'has ended');
  perform public.chat_store_message(m1, s1, rahim, 'customer', ct1, 1);
  perform t.fails(format('select public.chat_store_message(%L, %L, %L, %L, %L, 1)', m1, s1, rahim, 'customer', ct1), 'duplicate');
  perform t.reset();
  perform t.as_user(mgr2);
  perform t.eq('officer may reply', public.chat_prepare_send(s1) ->> 'senderRole', 'officer');
  perform t.reset();
  perform t.as_service();
  perform public.chat_store_message(m2, s1, mgr2, 'officer', ct2, 1);
  perform t.reset();
  perform t.eq('officer reply recorded on the session', (select has_officer_reply from public.chat_sessions where id = s1), true);
  perform t.eq('officer assigned', (select assigned_officer from public.chat_sessions where id = s1), mgr2);

  -- direct reads: participants only, ciphertext only
  perform t.as_user(rahim);
  perform t.eq('customer sees own messages (ciphertext)', (select count(*) from public.chat_messages)::int, 2);
  perform t.ok('stored text is not readable', (select bool_and(ciphertext like 'AAAA-ciphertext-%') from public.chat_messages));
  perform t.fails($q$insert into public.chat_messages(id, session_id, sender_id, sender_role, ciphertext) values (gen_random_uuid(), gen_random_uuid(), auth.uid(), 'customer', 'xxxxxxxxxxxxxxxxxxxxxxxx')$q$, 'permission denied');
  perform t.fails($q$select * from public.chat_history_messages$q$, 'permission denied');
  perform t.reset();
  perform t.as_user(nusrat);
  perform t.eq('other customer sees no messages', (select count(*) from public.chat_messages)::int, 0);
  perform t.reset();
  perform t.as_user(mgr3);
  perform t.eq('manager without chat.support sees no messages', (select count(*) from public.chat_messages)::int, 0);
  perform t.reset();
  perform t.as_user(mgr2);
  perform t.eq('officer sees messages', (select count(*) from public.chat_messages)::int, 2);
  perform t.reset();
  perform t.fails($q$update public.chat_messages set ciphertext = 'tampered-ciphertext-value-1'$q$, 'append-only');

  -- reading through the authorise + fetch pair
  perform t.as_user(rahim);
  perform t.eq('owner authorised', public.chat_authorize_read(s1) ->> 'scope', 'active');
  perform t.reset();
  perform t.as_service();
  msgs := public.chat_fetch_messages(s1, 'active');
  perform t.eq('fetch returns both, oldest first', msgs -> 0 ->> 'ciphertext', ct1);
  perform t.eq('second is the officer reply', msgs -> 1 ->> 'senderRole', 'officer');
  perform t.eq('sender name included', msgs -> 1 ->> 'senderName', 'Manager Two');
  created := (msgs -> 1 ->> 'createdAt')::timestamptz;
  perform t.eq('cursor fetch returns only newer-or-equal', jsonb_array_length(public.chat_fetch_messages(s1, 'active', created)), 1);
  perform t.reset();

  ------------------------------------------------------------ inactivity: closed only when BOTH sides are idle (migration 17)
  update public.chat_sessions set last_customer_activity_at = now() - interval '100 seconds',
         last_officer_activity_at = now() - interval '100 seconds' where id = s1;
  perform t.as_service();
  perform t.eq('100 s idle: still open', public.chat_mark_inactive(), 0);
  perform t.reset();
  -- the customer is idle for 181 s but the officer was active a moment ago => the chat stays open
  update public.chat_sessions set last_customer_activity_at = now() - interval '181 seconds',
         last_officer_activity_at = now() - interval '30 seconds' where id = s1;
  perform t.as_service();
  perform t.eq('customer idle, officer active: open', public.chat_mark_inactive(), 0);
  perform t.reset();
  -- ... and the other way round
  update public.chat_sessions set last_customer_activity_at = now() - interval '30 seconds',
         last_officer_activity_at = now() - interval '181 seconds' where id = s1;
  perform t.as_service();
  perform t.eq('officer idle, customer active: open', public.chat_mark_inactive(), 0);
  perform t.reset();
  perform t.eq('session still active', (select count(*) from public.chat_sessions where id = s1)::int, 1);
  perform t.eq('messages kept', (select count(*) from public.chat_messages where session_id = s1)::int, 2);

  -- officer interaction (heartbeat) counts as activity; customers cannot use it; ended chats are refused
  update public.chat_sessions set last_officer_activity_at = now() - interval '170 seconds' where id = s1;
  perform t.as_user(mgr2);
  perform public.chat_officer_heartbeat(s1);
  perform t.reset();
  perform t.ok('officer heartbeat refreshed', (select last_officer_activity_at from public.chat_sessions where id = s1) > now() - interval '5 seconds');
  perform t.as_user(rahim);
  perform t.fails(format('select public.chat_officer_heartbeat(%L)', s1), 'permission');
  perform t.reset();
  perform t.as_user(mgr2);
  perform t.fails(format('select public.chat_officer_heartbeat(%L)', gen_random_uuid()), 'has ended');
  perform t.reset();

  -- a leaving customer is "disconnected" but the chat stays open; coming back simply continues it
  perform t.as_user(rahim);
  perform public.chat_disconnect(s1);
  perform t.eq('left the screen', (select connected from public.chat_sessions where id = s1), false);
  perform t.eq('my active chat is reported (not connected)', (public.chat_my_active() ->> 'connected')::boolean, false);
  perform t.reset();
  perform t.as_user(mgr2);   -- the officer can reply while the customer is away
  perform public.chat_prepare_send(s1);
  perform t.reset();
  perform t.as_service();
  perform public.chat_store_message(m3, s1, mgr2, 'officer', ct3, 1);
  perform t.reset();
  perform t.ok('customer is told about the reply while away', exists (select 1 from public.notifications where user_id = rahim and title = 'Support replied'));
  perform t.as_user(rahim);
  j := public.chat_start();                                 -- resume of the still-open chat
  perform t.eq('resume keeps the same session', (j ->> 'id')::uuid, s1);
  perform t.eq('resume reconnects', (j ->> 'connected')::boolean, true);
  perform t.eq('and keeps the conversation', (select count(*) from public.chat_messages)::int, 3);
  perform public.chat_heartbeat(s1);
  perform t.eq('sending works', public.chat_prepare_send(s1) ->> 'senderRole', 'customer');
  perform public.chat_disconnect(s1);
  perform public.chat_heartbeat(s1);                        -- interaction reconnects, no stale "disconnected" error
  perform t.eq('heartbeat reconnects', (select connected from public.chat_sessions where id = s1), true);
  perform t.reset();
  perform t.as_user(nusrat);
  perform public.chat_disconnect(s1);                      -- not hers: no effect
  perform t.reset();
  perform t.eq('others cannot disconnect my chat', (select connected from public.chat_sessions where id = s1), true);

  -- BOTH idle >= 180 s => the server closes it exactly once, archives it, and a new chat is brand new
  perform t.as_user(nusrat);
  j := public.chat_start();
  perform t.reset();
  declare sn uuid := (j ->> 'id')::uuid; sn2 uuid; mn uuid := gen_random_uuid();
  begin
    perform t.as_service();
    perform public.chat_store_message(mn, sn, nusrat, 'customer', 'CCCC-ciphertext-' || md5('n'), 1);
    perform t.reset();
    update public.chat_sessions set last_customer_activity_at = now() - interval '181 seconds',
           last_officer_activity_at = now() - interval '181 seconds' where id = sn;
    perform t.as_service();
    perform t.eq('both idle: closed once', public.chat_mark_inactive(), 1);
    perform t.eq('second sweep does nothing', public.chat_mark_inactive(), 0);
    perform t.reset();
    perform t.eq('active row gone', (select count(*) from public.chat_sessions where id = sn)::int, 0);
    perform t.eq('archived once', (select count(*) from public.chat_history_sessions where id = sn)::int, 1);
    perform t.eq('reason inactivity', (select close_reason from public.chat_history_sessions where id = sn), 'inactivity');
    perform t.eq('closed by the system', (select closed_by_role from public.chat_history_sessions where id = sn), 'system');
    perform t.eq('message archived, none lost', (select count(*) from public.chat_history_messages where session_id = sn and id = mn)::int, 1);
    perform t.ok('customer told', exists (select 1 from public.notifications where user_id = nusrat and title = 'Support chat ended'));
    perform t.as_user(nusrat);
    perform t.eq('no "chat in progress" any more', public.chat_my_active() is null, true);
    perform t.fails(format('select public.chat_heartbeat(%L)', sn), 'has ended');
    perform t.fails(format('select public.chat_prepare_send(%L)', sn), 'has ended');
    sn2 := (public.chat_start() ->> 'id')::uuid;
    perform t.reset();
    perform t.ok('new chat is a brand-new session', sn2 <> sn);
    perform t.eq('and empty', (select count(*) from public.chat_messages where session_id = sn2)::int, 0);
    perform t.as_service();
    perform t.fails(format('select public.chat_store_message(%L, %L, %L, ''customer'', %L, 1)', gen_random_uuid(), sn, nusrat, 'DDDD-ciphertext-' || md5('late')), 'has ended');
    perform t.reset();
    -- a customer who starts a chat after a stale one is closed first never "continues" the old one
    update public.chat_sessions set last_customer_activity_at = now() - interval '400 seconds',
           last_officer_activity_at = now() - interval '400 seconds' where id = sn2;
    perform t.as_user(nusrat);
    j := public.chat_start();
    perform t.reset();
    perform t.ok('stale chat replaced by a fresh one', (j ->> 'id')::uuid <> sn2 and (j ->> 'resumed')::boolean = false);
    perform t.as_user(nusrat);
    perform public.chat_close((j ->> 'id')::uuid);
    perform t.reset();
  end;

  ------------------------------------------------------------ blocked officers lose access at once
  perform t.as_user(admin);
  perform public.admin_set_manager_blocked(mgr2, true, 'test');
  perform t.reset();
  perform t.as_user(mgr2);
  perform t.fails('select public.chat_list_sessions()', 'blocked');
  perform t.fails(format('select public.chat_prepare_send(%L)', s1), 'blocked');
  perform t.eq('blocked officer sees no messages', (select count(*) from public.chat_messages)::int, 0);
  perform t.reset();
  perform t.as_user(admin);
  perform public.admin_set_manager_blocked(mgr2, false);
  perform t.reset();

  ------------------------------------------------------------ closing archives everything, exactly once
  perform t.as_user(nusrat);
  perform t.fails(format('select public.chat_close(%L)', s1), 'permission');
  perform t.reset();
  perform t.as_user(rahim);
  j := public.chat_close(s1);
  perform t.reset();
  perform t.eq('closed', (j ->> 'closed')::boolean, true);
  perform t.eq('three messages archived', (j ->> 'messages')::int, 3);
  perform t.eq('active session gone', (select count(*) from public.chat_sessions where id = s1)::int, 0);
  perform t.eq('active messages gone', (select count(*) from public.chat_messages where session_id = s1)::int, 0);
  perform t.eq('history session recorded', (select count(*) from public.chat_history_sessions where id = s1 and closed_by = rahim and closed_by_role = 'customer')::int, 1);
  perform t.eq('history keeps every message', (select count(*) from public.chat_history_messages where session_id = s1)::int, 3);
  perform t.eq('original ciphertext preserved', (select ciphertext from public.chat_history_messages where id = m1), ct1);
  perform t.eq('original sender preserved', (select sender_id from public.chat_history_messages where id = m2), mgr2);
  perform t.eq('original timestamp preserved', (select created_at from public.chat_history_messages where id = m2), created);
  perform t.eq('message_count matches', (select message_count from public.chat_history_sessions where id = s1), 3);
  perform t.as_user(rahim);
  j := public.chat_close(s1);
  perform t.reset();
  perform t.eq('closing twice is harmless', (j ->> 'alreadyClosed')::boolean, true);
  perform t.eq('and does not duplicate history', (select count(*) from public.chat_history_messages where session_id = s1)::int, 3);
  perform t.as_user(nusrat);
  perform t.fails(format('select public.chat_close(%L)', s1), 'Chat not found');
  perform t.fails(format('select public.chat_authorize_read(%L)', s1), 'Chat not found');
  perform t.reset();
  perform t.fails($q$update public.chat_history_messages set ciphertext = 'tampered-ciphertext-value-1'$q$, 'append-only');
  perform t.fails($q$delete from public.chat_history_sessions$q$, 'append-only');
  perform t.as_user(rahim);
  perform t.fails($q$select * from public.chat_history_sessions$q$, 'permission denied');
  perform t.reset();

  -- history is readable by its customer and by officers, scoped as history
  perform t.as_user(rahim);
  perform t.fails(format('select public.chat_authorize_read(%L)', s1), 'Chat not found');   -- customers have no chat history
  perform t.fails('select public.chat_history_list()', 'permission');
  perform t.reset();
  perform t.as_user(mgr2);   -- Chat Support has no chat.history
  perform t.fails(format('select public.chat_authorize_read(%L)', s1), 'Chat not found');
  perform t.fails('select public.chat_history_list()', 'permission');
  perform t.reset();
  perform t.as_user(mgr1);
  perform t.eq('officer reads history', public.chat_authorize_read(s1) ->> 'scope', 'history');
  j := public.chat_history_list();
  perform t.ok('officer history includes customer name', j::text like '%Rahim Uddin%');
  perform t.reset();
  perform t.as_user(nusrat);
  perform t.fails('select public.chat_history_list()', 'permission');
  perform t.fails(format('select public.chat_authorize_read(%L)', s1), 'Chat not found');
  perform t.reset();
  perform t.as_service();
  perform t.eq('history messages served from history', jsonb_array_length(public.chat_fetch_messages(s1, 'history')), 3);
  perform t.eq('and no longer from active', jsonb_array_length(public.chat_fetch_messages(s1, 'active')), 0);
  perform t.reset();

  ------------------------------------------------------------ a new chat is a brand-new, empty session
  perform t.as_user(rahim);
  j := public.chat_start();
  perform t.reset();
  s2 := (j ->> 'id')::uuid;
  perform t.ok('new session id', s2 <> s1);
  perform t.eq('not a resume', (j ->> 'resumed')::boolean, false);
  perform t.eq('clean conversation', (select count(*) from public.chat_messages where session_id = s2)::int, 0);
  perform t.eq('officers are told again', (select count(*) from public.notifications where user_id = mgr1 and title = 'New support chat')::int, 5);   -- rahim x2 + nusrat's three chats above

  -- an officer closing records who closed it and tells the customer
  perform t.as_service();
  perform public.chat_store_message(gen_random_uuid(), s2, rahim, 'customer', 'BBBB-ciphertext-' || md5('x'), 1);
  perform t.reset();
  perform t.as_user(mgr2);
  j := public.chat_close(s2);
  perform t.reset();
  perform t.eq('officer close archived 1 message', (j ->> 'messages')::int, 1);
  perform t.eq('closed_by_role officer', (select closed_by_role from public.chat_history_sessions where id = s2), 'officer');
  perform t.ok('customer told the chat was closed', exists (select 1 from public.notifications where user_id = rahim and title = 'Support chat closed'));
  perform t.as_user(rahim);
  perform t.eq('customer has no active chat now', public.chat_my_active() is null, true);
  perform t.reset();
  perform t.as_user(mgr1);
  perform t.ok('staff history lists the closed chats', jsonb_array_length(public.chat_history_list()) >= 2);
  perform t.reset();

  -- admin may close too and is recorded as admin
  perform t.as_user(rahim);
  s2 := (public.chat_start() ->> 'id')::uuid;
  perform t.reset();
  perform t.as_user(admin);
  perform public.chat_close(s2);
  perform t.reset();
  perform t.eq('closed_by_role admin', (select closed_by_role from public.chat_history_sessions where id = s2), 'admin');
end $$;
