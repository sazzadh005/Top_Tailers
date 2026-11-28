-- Admin-only chat reporting / export, settings.
do $$
declare admin uuid; rahim uuid; nusrat uuid; mgr1 uuid; mgr2 uuid; j jsonb; x jsonb;
begin
  perform t.seed_people();
  admin := t.person('admin'); rahim := t.person('rahim'); nusrat := t.person('nusrat'); mgr1 := t.person('mgr1'); mgr2 := t.person('mgr2');
  perform t.seed_managers();
  -- three archived chats: 60 s customer-closed (Nov 3), 600 s officer-closed (Nov 10), 181 s inactivity (Nov 20); Dhaka dates
  insert into public.chat_history_sessions(id, customer_id, assigned_officer, started_at, closed_at, closed_by, closed_by_role, close_reason, message_count) values
   ('00000000-0000-0000-0000-0000000000c1', rahim, mgr2, '2026-11-03 10:00+06', '2026-11-03 10:01+06', rahim, 'customer', 'customer', 4),
   ('00000000-0000-0000-0000-0000000000c2', nusrat, mgr1, '2026-11-10 10:00+06', '2026-11-10 10:10+06', mgr1, 'officer', 'officer', 12),
   ('00000000-0000-0000-0000-0000000000c3', rahim, null, '2026-11-20 23:00+06', '2026-11-20 23:03:01+06', null, 'system', 'inactivity', 1);

  -- admin only
  perform t.as_user(mgr1);
  perform t.fails($q$select public.admin_chat_report('{}')$q$, 'shop admin');
  perform t.fails($q$select public.admin_chat_export('{}')$q$, 'shop admin');
  perform t.fails($q$select public.admin_set_chat_inactivity(60)$q$, 'shop admin');
  perform t.reset();
  perform t.as_user(rahim);
  perform t.fails($q$select public.admin_chat_report('{}')$q$, 'shop admin');
  perform t.reset();

  perform t.as_user(admin);
  j := public.admin_chat_report('{}');
  perform t.ok('all rows', (j -> 'summary' ->> 'total')::int >= 3);
  j := public.admin_chat_report('{"from":"2026-11-03","to":"2026-11-10"}');
  perform t.eq('date range (inclusive, Dhaka)', (j -> 'summary' ->> 'total')::int, 2);
  j := public.admin_chat_report('{"from":"2026-11-20","to":"2026-11-20"}');
  perform t.eq('one day incl. 23:03 local', (j -> 'summary' ->> 'total')::int, 1);
  j := public.admin_chat_report('{"reason":"inactivity"}');
  perform t.ok('reason filter', (j -> 'summary' ->> 'total')::int >= 1 and j -> 'items' -> 0 ->> 'closeReason' = 'inactivity');
  j := public.admin_chat_report('{"from":"2026-11-01","to":"2026-11-30","minSeconds":200,"maxSeconds":900}');
  perform t.eq('duration filter', (j -> 'summary' ->> 'total')::int, 1);
  perform t.eq('duration value', (j -> 'items' -> 0 ->> 'durationSeconds')::int, 600);
  j := public.admin_chat_report('{"from":"2026-11-01","to":"2026-11-30","search":"nusrat"}');
  perform t.eq('customer search', (j -> 'summary' ->> 'total')::int, 1);
  j := public.admin_chat_report('{"from":"2026-11-01","to":"2026-11-30","search":"manager two"}');
  perform t.eq('officer search', (j -> 'summary' ->> 'total')::int, 1);
  j := public.admin_chat_report('{"search":"%"}');
  perform t.eq('wildcards are literal', (j -> 'summary' ->> 'total')::int, 0);
  j := public.admin_chat_report('{"from":"2026-11-01","to":"2026-11-30"}', 2, 0);
  perform t.eq('paging size', jsonb_array_length(j -> 'items'), 2);
  perform t.eq('total unaffected by paging', (j -> 'summary' ->> 'total')::int, 3);
  perform t.ok('summary by reason', j -> 'summary' -> 'byReason' ->> 'inactivity' = '1' and j -> 'summary' -> 'byReason' ->> 'officer' = '1');
  perform t.eq('avg duration', (j -> 'summary' ->> 'avgDurationSeconds')::int, 280);   -- (60+600+181)/3
  x := public.admin_chat_export('{"from":"2026-11-01","to":"2026-11-30"}');
  perform t.eq('export rows', jsonb_array_length(x -> 'items'), 3);
  perform t.eq('export not truncated', (x ->> 'truncated')::boolean, false);
  perform t.ok('no message text in export', not (x::text like '%ciphertext%'));
  perform t.fails($q$select public.admin_chat_report('{"from":"2026-12-01","to":"2026-11-01"}')$q$, 'start date');
  perform t.fails($q$select public.admin_chat_report('{"reason":"bogus"}')$q$, 'termination reason');
  perform t.fails($q$select public.admin_chat_report('{"minSeconds":50,"maxSeconds":10}')$q$, 'Minimum duration');

  -- configurable inactivity
  perform t.fails($q$select public.admin_set_chat_inactivity(5)$q$, '30 and 3600');
  perform t.eq('set to 240', (public.admin_set_chat_inactivity(240) ->> 'inactivitySeconds')::int, 240);
  perform t.eq('read back', (public.admin_get_chat_settings() ->> 'inactivitySeconds')::int, 240);
  perform public.admin_set_chat_inactivity(180);
  perform t.reset();
  raise notice 'chat report suite OK';
end $$;
