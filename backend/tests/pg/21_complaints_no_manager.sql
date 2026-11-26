-- With nobody able to act at manager level, a complaint goes straight to the Admin.
do $$
declare admin uuid; rahim uuid; mgr1 uuid; mgr2 uuid; j jsonb; lvl text; st text; why text; due timestamptz;
begin
  perform t.seed_people();
  admin := t.person('admin'); rahim := t.person('rahim'); mgr1 := t.person('mgr1'); mgr2 := t.person('mgr2');

  perform t.as_user(rahim);
  j := public.submit_complaint(t.complaint_input());
  perform t.reset();
  select assigned_level, status, escalation_reason, sla_due_at into lvl, st, why, due from public.complaints where id = (j ->> 'id')::uuid;
  perform t.eq('no managers: admin level', lvl, 'admin');
  perform t.eq('no managers: escalated status', st, 'escalated');
  perform t.eq('no managers: reason', why, 'no_manager');
  perform t.ok('no SLA timer when admin owns it', due is null);
  perform t.ok('admin notified', exists (select 1 from public.notifications where user_id = admin and title like 'New complaint %'));

  -- a blocked manager, and a manager who cannot act, do not count
  perform t.as_service();
  perform public.admin_promote_manager(mgr1, (select id from public.manager_roles where name = 'Senior Manager'), admin);
  perform public.admin_promote_manager(mgr2, (select id from public.manager_roles where name = 'Chat Support'), admin);
  perform t.reset();
  perform t.as_user(admin);
  perform public.admin_set_manager_blocked(mgr1, true, 'on leave');
  perform t.reset();
  perform t.as_user(rahim);
  j := public.submit_complaint(t.complaint_input('{"subject":"Another problem"}'));
  perform t.reset();
  perform t.eq('blocked/non-acting managers are skipped', (select assigned_level from public.complaints where id = (j ->> 'id')::uuid), 'admin');
  perform t.eq('blocked manager not notified', (select count(*) from public.notifications where user_id = mgr1 and title like 'New complaint %')::int, 0);

  -- unblock: new complaints go to the managers again
  perform t.as_user(admin);
  perform public.admin_set_manager_blocked(mgr1, false);
  perform t.reset();
  perform t.as_user(rahim);
  j := public.submit_complaint(t.complaint_input('{"subject":"Third problem"}'));
  perform t.reset();
  perform t.eq('manager available again', (select assigned_level from public.complaints where id = (j ->> 'id')::uuid), 'manager');
  perform t.eq('manager notified', (select count(*) from public.notifications where user_id = mgr1 and title like 'New complaint %')::int, 1);
end $$;
