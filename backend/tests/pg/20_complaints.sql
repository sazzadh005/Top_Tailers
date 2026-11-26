-- Complaints: SLA calendar, ticket ids, validation, visibility, workflow, escalation.
do $$
declare
  admin uuid; rahim uuid; nusrat uuid; mgr1 uuid; mgr2 uuid; mgr3 uuid;
  j jsonb; c1 uuid; c2 uuid; ticket text; n int; a1 jsonb; a2 jsonb; r_act uuid; txt text; due_t timestamptz; lvl text; c3 uuid; c4 uuid; k int; r_chat uuid;
begin
  perform t.seed_people();
  admin := t.person('admin'); rahim := t.person('rahim'); nusrat := t.person('nusrat');
  mgr1 := t.person('mgr1'); mgr2 := t.person('mgr2'); mgr3 := t.person('mgr3');
  perform t.seed_managers();

  ---------------------------------------------------------------- SLA calendar (Sat-Thu 10:00-19:00 Asia/Dhaka, 6h)
  perform t.eq('same-day', public.sla_due_from('2026-11-21 11:00+06'), '2026-11-21 17:00+06'::timestamptz);
  perform t.eq('spills to next working day', public.sla_due_from('2026-11-21 16:00+06'), '2026-11-22 13:00+06'::timestamptz);
  perform t.eq('skips Friday', public.sla_due_from('2026-11-26 17:00+06'), '2026-11-28 14:00+06'::timestamptz);
  perform t.eq('Friday start waits for Saturday', public.sla_due_from('2026-11-27 12:00+06'), '2026-11-28 16:00+06'::timestamptz);
  perform t.ok('not a wall-clock timer', public.sla_due_from('2026-11-27 12:00+06') <> '2026-11-27 12:00+06'::timestamptz + interval '6 hours');
  perform t.eq('before opening time', public.sla_due_from('2026-11-21 07:00+06'), '2026-11-21 16:00+06'::timestamptz);
  perform t.eq('after closing time', public.sla_due_from('2026-11-21 21:00+06'), '2026-11-22 16:00+06'::timestamptz);
  perform t.eq('exactly at closing', public.add_working_time('2026-11-21 19:00+06', 3600), '2026-11-22 11:00+06'::timestamptz);

  -- admin controls the calendar
  perform t.as_user(admin);
  perform public.admin_add_holiday('2026-11-22', 'Test holiday');
  perform t.reset();
  perform t.eq('holiday skipped', public.sla_due_from('2026-11-21 16:00+06'), '2026-11-23 13:00+06'::timestamptz);
  perform t.as_user(admin);
  j := public.admin_remove_holiday('2026-11-22');
  perform t.eq('holiday removed', jsonb_array_length(j -> 'holidays'), 0);
  j := public.admin_save_sla_settings('{"slaHours":4,"dayStart":"09:00","dayEnd":"17:00","workDays":[1,2,3,4,5]}'::jsonb);
  perform t.eq('settings saved', j ->> 'dayStart', '09:00');
  perform t.reset();
  perform t.eq('custom calendar (Mon-Fri 9-17, 4h)', public.sla_due_from('2026-11-26 16:00+06'), '2026-11-27 12:00+06'::timestamptz);
  perform t.as_user(admin);
  perform t.fails($q$select public.admin_save_sla_settings('{"dayStart":"18:00","dayEnd":"09:00"}'::jsonb)$q$, 'not valid');
  perform t.fails($q$select public.admin_save_sla_settings('{"timezone":"Mars/Phobos"}'::jsonb)$q$, 'Unknown timezone');
  perform t.fails($q$select public.admin_save_sla_settings('{"workDays":[]}'::jsonb)$q$, 'not valid');
  perform t.fails($q$select public.admin_save_sla_settings('{"workDays":[8]}'::jsonb)$q$, 'not valid');
  perform t.fails($q$select public.admin_save_sla_settings('{"slaHours":0}'::jsonb)$q$, 'not valid');
  perform public.admin_save_sla_settings('{"slaHours":6,"dayStart":"10:00","dayEnd":"19:00","workDays":[6,7,1,2,3,4]}'::jsonb);
  perform t.reset();
  perform t.as_user(mgr1);
  perform t.fails($q$select public.admin_get_sla_settings()$q$, 'Only the shop admin');
  perform t.fails($q$select public.admin_add_holiday('2026-12-25')$q$, 'Only the shop admin');
  perform t.reset();
  perform t.as_user(rahim);
  perform t.fails($q$select public.admin_save_sla_settings('{}'::jsonb)$q$, 'Only the shop admin');
  perform t.reset();

  ---------------------------------------------------------------- ticket ids
  perform t.eq('ticket format', public.next_complaint_ticket() ~ '^TT-C[0-9]{8}[0-9]{6}$', true);
  perform t.as_user(admin);
  perform t.fails($q$select public.next_complaint_ticket()$q$, 'permission denied');
  perform t.reset();
  select count(distinct public.next_complaint_ticket()) into n from generate_series(1, 300);
  perform t.eq('300 tickets are all different', n, 300);

  ---------------------------------------------------------------- raising a complaint: validation
  perform t.as_anon();
  perform t.fails(format('select public.submit_complaint(%L)', t.complaint_input()), 'permission denied');
  perform t.reset();
  perform t.as_user(mgr1);
  perform t.fails(format('select public.submit_complaint(%L)', t.complaint_input()), 'Only customers');
  perform t.reset();
  perform t.as_user(admin);
  perform t.fails(format('select public.submit_complaint(%L)', t.complaint_input()), 'Only customers');
  perform t.reset();

  perform t.as_user(nusrat);
  perform t.fails(format('select public.submit_complaint(%L)', t.complaint_input('{"categoryId":null}')), 'category');
  perform t.fails(format('select public.submit_complaint(%L)', t.complaint_input(jsonb_build_object('categoryId', gen_random_uuid()))), 'category');
  perform t.fails(format('select public.submit_complaint(%L)', t.complaint_input('{"subcategoryId":null}')), 'subcategory');
  -- subcategory of a different category
  perform t.fails(format('select public.submit_complaint(%L)', t.complaint_input(jsonb_build_object('subcategoryId',
     (select s.id from public.complaint_subcategories s join public.complaint_categories c on c.id = s.category_id where c.name = 'Payment & Refund' limit 1)))), 'subcategory');
  perform t.fails(format('select public.submit_complaint(%L)', t.complaint_input('{"subject":"ab"}')), 'subject');
  perform t.fails(format('select public.submit_complaint(%L)', t.complaint_input('{"description":"too short"}')), 'Describe');
  perform t.fails(format('select public.submit_complaint(%L)', t.complaint_input('{"incidentAt":null}')), 'when it happened');
  perform t.fails(format('select public.submit_complaint(%L)', t.complaint_input(jsonb_build_object('incidentAt', now() + interval '2 days'))), 'when it happened');
  perform t.fails(format('select public.submit_complaint(%L)', t.complaint_input(jsonb_build_object('incidentAt', now() - interval '3 years'))), 'when it happened');
  perform t.fails(format('select public.submit_complaint(%L)', t.complaint_input('{"incidentAt":"banana"}')), 'when it happened');
  perform t.fails(format('select public.submit_complaint(%L)', t.complaint_input(jsonb_build_object('orderId', gen_random_uuid()))), 'order was not found');
  -- attachments: unknown asset, someone else's asset, wrong folder, too many
  perform t.fails(format('select public.submit_complaint(%L)', t.complaint_input(jsonb_build_object('attachments',
     jsonb_build_array(jsonb_build_object('url', 'https://res.cloudinary.com/hmpqmney/image/upload/v1/toptailers/complaints/never.jpg', 'publicId', 'toptailers/complaints/never'))))), 'attachments is not valid');
  perform t.fails(format('select public.submit_complaint(%L)', t.complaint_input(jsonb_build_object('attachments',
     jsonb_build_array(jsonb_build_object('url', 'https://evil.example.com/x.jpg', 'publicId', 'toptailers/complaints/x'))))), 'not valid');
  perform t.reset();
  a1 := t.upload(rahim, 'rahim-shot');          -- issued to Rahim
  perform t.as_user(nusrat);
  perform t.fails(format('select public.submit_complaint(%L)', t.complaint_input(jsonb_build_object('attachments', jsonb_build_array(a1)))), 'not valid');
  perform t.reset();
  perform t.eq('failed submissions leave no complaint', (select count(*) from public.complaints)::int, 0);

  ---------------------------------------------------------------- raising a complaint: success
  a1 := t.upload(rahim, 'rahim-ok-1');
  perform t.as_user(rahim);
  j := public.submit_complaint(t.complaint_input(jsonb_build_object('attachments', jsonb_build_array(a1))));
  perform t.reset();
  c1 := (j ->> 'id')::uuid; ticket := j ->> 'ticketNo';
  perform t.ok('ticket id format TT-CYYYYMMDDNNNNNN', ticket ~ '^TT-C[0-9]{8}[0-9]{6}$');
  perform t.eq('ticket date is today (shop timezone)', substr(ticket, 5, 8), to_char(now() at time zone 'Asia/Dhaka', 'YYYYMMDD'));
  perform t.eq('new complaint is open', j ->> 'status', 'open');
  perform t.ok('customer payload hides SLA/assignment', not (j ? 'slaDueAt') and not (j ? 'assignedLevel'));
  select sla_due_at, assigned_level into strict due_t, lvl from public.complaints where id = c1;
  perform t.eq('assigned to the manager pool', lvl, 'manager');
  perform t.eq('SLA is 6 working hours from creation', due_t, public.sla_due_from(now()));
  perform t.ok('SLA deadline is in the future', due_t > now());
  perform t.eq('every complaint-capable manager notified', (select count(*) from public.notifications
      where user_id in (mgr1, mgr2, mgr3) and title = 'New complaint ' || ticket)::int, 3);
  perform t.eq('admin is not notified yet', (select count(*) from public.notifications where user_id = admin and title like '%' || ticket)::int, 0);
  perform t.eq('customer is notified', (select count(*) from public.notifications where user_id = rahim and title = 'Complaint received')::int, 1);
  perform t.eq('attachment stored', (select count(*) from public.complaint_attachments where complaint_id = c1)::int, 1);

  -- customers see only their own complaints
  perform t.as_user(nusrat);
  perform t.eq('other customer sees none', jsonb_array_length(public.my_complaints()), 0);
  perform t.fails(format('select public.get_complaint(%L)', c1), 'Complaint not found');
  perform t.fails(format('select public.add_complaint_comment(%L, %L)', c1, 'sneaky'), 'Complaint not found');
  perform t.eq('direct table read hides others', (select count(*) from public.complaints)::int, 0);
  perform t.reset();
  perform t.as_user(rahim);
  perform t.eq('owner sees theirs', jsonb_array_length(public.my_complaints()), 1);
  perform t.fails('select public.list_complaints()', 'permission');
  perform t.reset();

  ---------------------------------------------------------------- permissions inside the manager pool
  perform t.as_user(mgr2);   -- Chat Support: may view only
  j := public.list_complaints();
  perform t.eq('view-only manager lists complaints', jsonb_array_length(j -> 'items'), 1);
  j := public.get_complaint(c1);
  perform t.eq('view-only manager cannot act', (j ->> 'canAct')::boolean, false);
  perform t.eq('view-only manager has no internal access', (j ->> 'canInternal')::boolean, false);
  perform t.fails(format('select public.add_complaint_comment(%L, %L)', c1, 'hi'), 'permission');
  perform t.fails(format('select public.resolve_complaint(%L, %L, %L)', c1, 'solved', 'Fixed it for you'), 'permission');
  perform t.fails(format('select public.escalate_complaint(%L, %L)', c1, 'cannot do this'), 'permission');
  perform t.reset();

  ---------------------------------------------------------------- comments: internal vs external
  a2 := t.upload(mgr3, 'mgr-internal-shot');
  perform t.as_user(mgr3);
  j := public.add_complaint_comment(c1, 'INTERNAL-SECRET-1: customer seems to be right', 'internal', jsonb_build_array(a2));
  perform t.eq('status moves to in_progress on first action', j ->> 'status', 'in_progress');
  j := public.add_complaint_comment(c1, 'Hello customer, we are checking with the courier.');
  perform t.eq('manager sees both comment types', jsonb_array_length(j -> 'comments'), 2);
  perform t.eq('manager can act', (j ->> 'canAct')::boolean, true);
  perform t.fails(format('select public.add_complaint_comment(%L, %L, %L)', c1, ' ', 'external'), 'Write a message');
  perform t.fails(format('select public.add_complaint_comment(%L, %L, %L)', c1, 'x', 'secret'), 'Invalid comment type');
  perform t.reset();
  perform t.eq('first response recorded', (select first_response_at is not null from public.complaints where id = c1), true);
  perform t.eq('customer notified of the external reply', (select count(*) from public.notifications
      where user_id = rahim and title = 'Update on ' || ticket)::int, 1);

  perform t.as_user(rahim);
  j := public.get_complaint(c1);
  txt := j::text;
  perform t.ok('customer never sees internal text', position('INTERNAL-SECRET' in txt) = 0);
  perform t.ok('customer sees the external reply', position('checking with the courier' in txt) > 0);
  perform t.eq('customer sees only external comments', jsonb_array_length(j -> 'comments'), 1);
  perform t.ok('customer cannot see the internal attachment', position('mgr-internal-shot' in txt) = 0);
  perform t.ok('customer payload has no staff fields', not (j ? 'assignedLevel') and not (j ? 'slaDueAt') and not (j ? 'customerPhone'));
  perform t.eq('direct read: no internal comments', (select count(*) from public.complaint_comments where visibility = 'internal')::int, 0);
  perform t.eq('direct read: no internal attachments', (select count(*) from public.complaint_attachments where visibility = 'internal')::int, 0);
  perform t.eq('direct read: no internal events', (select count(*) from public.complaint_events where visibility = 'internal')::int, 0);
  perform t.eq('direct read: external comment visible', (select count(*) from public.complaint_comments)::int, 1);
  perform t.fails(format('select public.add_complaint_comment(%L, %L, %L)', c1, 'my own note', 'internal'), 'permission');
  perform t.fails(format($q$insert into public.complaint_comments(complaint_id, author_role, visibility, body) values (%L, 'customer', 'internal', 'x')$q$, c1), 'permission denied');
  j := public.add_complaint_comment(c1, 'Thanks, any update?');
  perform t.eq('customer reply stored', jsonb_array_length(j -> 'comments'), 2);
  perform t.reset();

  perform t.as_user(mgr2);   -- view-only manager: internal hidden
  txt := public.get_complaint(c1)::text;
  perform t.ok('manager without internal permission cannot read internal notes', position('INTERNAL-SECRET' in txt) = 0);
  perform t.eq('and not through direct reads', (select count(*) from public.complaint_comments where body like 'INTERNAL%')::int, 0);
  perform t.reset();
  perform t.as_user(mgr3);
  perform t.ok('authorised manager reads internal notes', position('INTERNAL-SECRET' in public.get_complaint(c1)::text) > 0);
  perform t.reset();
  perform t.as_user(admin);
  j := public.get_complaint(c1);
  perform t.ok('admin reads everything', position('INTERNAL-SECRET' in j::text) > 0 and position('mgr-internal-shot' in j::text) > 0);
  perform t.eq('admin sees SLA fields', j ->> 'assignedLevel', 'manager');
  perform t.reset();

  -- nobody can edit history or write tables directly
  perform t.as_user(admin);
  perform t.fails($q$update public.complaints set status = 'closed'$q$, 'permission denied');
  perform t.fails($q$delete from public.complaint_comments$q$, 'permission denied');
  perform t.reset();
  perform t.fails($q$update public.complaint_comments set body = 'tampered'$q$, 'append-only');
  perform t.fails($q$delete from public.complaint_events$q$, 'append-only');
  perform t.as_anon();
  perform t.fails($q$select * from public.complaints$q$, 'permission denied');
  perform t.reset();

  -- admin attaches extra evidence at any stage; customers attach to their own complaint
  a1 := t.upload(admin, 'admin-extra');
  a2 := t.upload(rahim, 'rahim-extra');
  perform t.as_user(admin);
  j := public.add_complaint_attachments(c1, jsonb_build_array(a1), 'external');
  perform t.reset();
  perform t.as_user(rahim);
  j := public.add_complaint_attachments(c1, jsonb_build_array(a2));
  perform t.ok('customer sees the admin attachment', position('admin-extra' in j::text) > 0);
  perform t.fails(format('select public.add_complaint_attachments(%L, %L, %L)', c1, jsonb_build_array(jsonb_build_object('url','https://res.cloudinary.com/hmpqmney/image/upload/v1/toptailers/complaints/fake.jpg','publicId','toptailers/complaints/fake')), 'external'), 'not valid');
  perform t.reset();

  ---------------------------------------------------------------- escalation by a manager (internal comment only)
  select id into r_chat from public.manager_roles where name = 'Chat Support';
  perform t.as_user(admin);
  j := public.admin_save_manager_role('{"name":"Act Only","permissions":["complaints.view","complaints.act"]}'::jsonb);
  perform public.admin_set_manager_role(mgr2, (j ->> 'id')::uuid);
  perform t.reset();
  perform t.as_user(mgr2);   -- may act but has no internal-note permission => cannot escalate
  perform t.fails(format('select public.escalate_complaint(%L, %L)', c1, 'Needs the admin to look'), 'permission');
  perform t.reset();
  perform t.as_user(admin);
  perform public.admin_set_manager_role(mgr2, r_chat);
  perform t.fails(format('select public.escalate_complaint(%L, %L)', c1, 'Admins do not escalate'), 'full access');
  perform t.reset();

  perform t.as_user(mgr3);
  perform t.fails(format('select public.escalate_complaint(%L, %L)', c1, 'no'), 'Explain why');
  j := public.escalate_complaint(c1, 'ESC-NOTE: refund above my limit, please decide.');
  perform t.reset();
  perform t.eq('escalated', j ->> 'status', 'escalated');
  perform t.eq('now at admin level', j ->> 'assignedLevel', 'admin');
  select sla_due_at into due_t from public.complaints where id = c1;
  perform t.ok('SLA timer stops on escalation', due_t is null);
  perform t.eq('escalation reason is manager', (select escalation_reason from public.complaints where id = c1), 'manager');
  perform t.ok('admin was notified', exists (select 1 from public.notifications where user_id = admin and title = 'Complaint escalated: ' || ticket));
  perform t.ok('the escalation note is an internal comment', exists (select 1 from public.complaint_comments
      where complaint_id = c1 and visibility = 'internal' and body like 'ESC-NOTE%'));
  perform t.as_user(rahim);
  txt := public.get_complaint(c1)::text;
  perform t.ok('customer cannot read the escalation note', position('ESC-NOTE' in txt) = 0);
  perform t.ok('customer sees the escalation as a status update', position('passed to the shop admin' in txt) > 0);
  perform t.reset();

  perform t.as_user(mgr3);   -- manager keeps read access but can no longer act
  j := public.get_complaint(c1);
  perform t.eq('manager can still view', j ->> 'status', 'escalated');
  perform t.eq('but cannot act', (j ->> 'canAct')::boolean, false);
  perform t.fails(format('select public.add_complaint_comment(%L, %L)', c1, 'still here'), 'now with the admin');
  perform t.fails(format('select public.resolve_complaint(%L, %L, %L)', c1, 'solved', 'I will fix it anyway'), 'now with the admin');
  perform t.fails(format('select public.escalate_complaint(%L, %L)', c1, 'twice is too many'), 'now with the admin');
  perform t.reset();

  perform t.as_user(admin);
  j := public.add_complaint_comment(c1, 'Admin here: reviewing the courier report.');
  j := public.add_complaint_comment(c1, 'ADMIN-INTERNAL: refund approved', 'internal');
  perform t.eq('admin can intervene at any stage', jsonb_array_length(j -> 'comments'), 8);
  -- admin hands it back to the managers
  perform t.fails(format('select public.admin_return_complaint_to_managers(%L, %L)', gen_random_uuid(), 'x'), 'not found');
  j := public.admin_return_complaint_to_managers(c1, 'Please follow up with the courier');
  perform t.eq('returned to managers', j ->> 'assignedLevel', 'manager');
  perform t.eq('back in progress', j ->> 'status', 'in_progress');
  perform t.reset();
  select sla_due_at into due_t from public.complaints where id = c1;
  perform t.ok('fresh SLA window after return', due_t is not null and due_t > now());
  perform t.as_user(mgr3);
  perform t.fails(format('select public.admin_return_complaint_to_managers(%L, %L)', c1, 'x'), 'Only the shop admin');
  perform t.reset();

  ---------------------------------------------------------------- resolving, reopening, closing
  perform t.as_user(mgr3);
  perform t.fails(format('select public.resolve_complaint(%L, %L, %L)', c1, 'solved', 'ok'), 'solution');
  perform t.fails(format('select public.resolve_complaint(%L, %L, %L)', c1, 'banana', 'Refund issued to your account'), 'Solved or Closed');
  j := public.resolve_complaint(c1, 'solved', 'Refund issued to your account today.');
  perform t.reset();
  perform t.eq('solved', j ->> 'status', 'solved');
  perform t.eq('solution stored', j ->> 'resolution', 'Refund issued to your account today.');
  perform t.ok('customer notified of the solution', exists (select 1 from public.notifications where user_id = rahim and title = 'Complaint solved: ' || ticket));
  perform t.eq('timer cleared', (select sla_due_at is null from public.complaints where id = c1), true);
  perform t.as_user(rahim);
  txt := public.get_complaint(c1)::text;
  perform t.ok('customer sees the solution comment', position('Refund issued to your account today.' in txt) > 0);
  j := public.add_complaint_comment(c1, 'The refund has not arrived yet.');
  perform t.eq('a customer reply reopens a solved complaint', j ->> 'status', 'open');
  perform t.reset();
  select sla_due_at, assigned_level into due_t, lvl from public.complaints where id = c1;
  perform t.ok('reopened with a new SLA window at manager level', due_t > now() and lvl = 'manager');
  perform t.as_user(mgr1);
  j := public.resolve_complaint(c1, 'closed', 'Confirmed the refund reached the customer.');
  perform t.eq('closed', j ->> 'status', 'closed');
  perform t.fails(format('select public.resolve_complaint(%L, %L, %L)', c1, 'solved', 'Trying again to resolve'), 'closed');
  perform t.fails(format('select public.add_complaint_comment(%L, %L)', c1, 'late message'), 'closed');
  perform t.reset();
  perform t.as_user(rahim);
  perform t.fails(format('select public.add_complaint_comment(%L, %L)', c1, 'one more thing'), 'closed');
  perform t.reset();
  perform t.as_user(admin);
  j := public.add_complaint_comment(c1, 'Admin note after closure', 'internal');   -- admin keeps unrestricted access
  perform t.eq('admin can still annotate a closed complaint', j ->> 'status', 'closed');
  perform t.fails(format('select public.add_complaint_comment(%L, %L)', c1, 'external after close'), 'closed');
  perform t.reset();

  ---------------------------------------------------------------- SLA escalation to Admin
  perform t.as_user(rahim);
  j := public.submit_complaint(t.complaint_input('{"subject":"Second late order"}')); c3 := (j ->> 'id')::uuid;
  j := public.submit_complaint(t.complaint_input('{"subject":"Third late order"}')); c4 := (j ->> 'id')::uuid;
  perform t.reset();
  perform t.as_service();
  perform t.eq('nothing overdue yet', public.escalate_overdue_complaints(), 0);
  perform t.reset();
  update public.complaints set sla_due_at = now() - interval '1 minute' where id in (c3, c4);
  perform t.as_service();
  perform t.eq('overdue complaints escalate', public.escalate_overdue_complaints(), 2);
  perform t.eq('and only once', public.escalate_overdue_complaints(), 0);
  perform t.reset();
  perform t.eq('escalated by SLA', (select escalation_reason from public.complaints where id = c3), 'sla');
  perform t.eq('now with admin', (select assigned_level from public.complaints where id = c3), 'admin');
  perform t.ok('admin notified of the SLA breach', exists (select 1 from public.notifications where user_id = admin and title = 'Complaint escalated: ' || (select ticket_no from public.complaints where id = c3)));
  perform t.ok('system note is internal', exists (select 1 from public.complaint_comments where complaint_id = c3 and author_role = 'system' and visibility = 'internal'));
  perform t.as_user(rahim);
  txt := public.get_complaint(c3)::text;
  perform t.ok('customer cannot see the system note', position('working-hour limit' in txt) = 0);
  perform t.eq('customer sees the status', (public.get_complaint(c3) ->> 'status'), 'escalated');
  perform t.reset();
  perform t.as_user(mgr3);
  perform t.fails(format('select public.add_complaint_comment(%L, %L)', c3, 'too late'), 'now with the admin');
  perform t.reset();

  -- lazy escalation: reading the list escalates anything overdue even if no scheduler ran
  perform t.as_user(rahim);
  j := public.submit_complaint(t.complaint_input('{"subject":"Fourth late order"}'));
  perform t.reset();
  update public.complaints set sla_due_at = now() - interval '5 minutes' where id = (j ->> 'id')::uuid;
  perform t.as_user(mgr1);
  perform t.eq('list sweeps overdue complaints', (public.list_complaints('escalated') -> 'items') @> jsonb_build_array(jsonb_build_object('id', j ->> 'id')), true);
  perform t.reset();

  ---------------------------------------------------------------- rate limit (5 complaints per hour per customer)
  perform t.as_user(rahim);
  perform public.submit_complaint(t.complaint_input('{"subject":"Fifth complaint"}'));
  perform t.fails(format('select public.submit_complaint(%L)', t.complaint_input('{"subject":"Sixth complaint"}')), 'Too many');
  perform t.reset();

  ---------------------------------------------------------------- uploads attached to complaints are never treated as orphans
  perform t.upload(rahim, 'orphan-never-used');
  update public.image_upload_tickets set issued_at = now() - interval '3 hours';
  perform t.as_service();
  perform public.queue_orphaned_uploads(interval '1 hour');
  perform t.reset();
  perform t.ok('unused upload is queued for cleanup', exists (select 1 from public.image_cleanup_queue where public_id = 'toptailers/complaints/orphan-never-used'));
  perform t.ok('attached upload is kept', not exists (select 1 from public.image_cleanup_queue where public_id = 'toptailers/complaints/rahim-ok-1'));
  insert into public.image_cleanup_queue(public_id) values ('toptailers/complaints/admin-extra');
  perform t.as_service();
  perform t.ok('claim skips attached assets', not ('toptailers/complaints/admin-extra' = any (public.claim_cloudinary_cleanup(50))));
  perform t.reset();

  ---------------------------------------------------------------- categories
  perform t.as_user(rahim);
  j := public.complaint_categories_list();
  perform t.ok('categories come with subcategories', jsonb_array_length(j) >= 5 and jsonb_array_length(j -> 0 -> 'subcategories') >= 1);
  perform t.reset();
  perform t.as_anon();
  perform t.fails('select public.complaint_categories_list()', 'permission denied');
  perform t.reset();
end $$;
