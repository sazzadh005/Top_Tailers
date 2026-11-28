-- Complaint flow: on-behalf creation, 700-char limit, assigned officer, 15-day customer visibility, internal attachments.
do $$
declare admin uuid; rahim uuid; nusrat uuid; mgr1 uuid; mgr2 uuid; agent uuid; r_agent uuid; j jsonb; c1 uuid; c2 uuid; x jsonb;
begin
  perform t.seed_people();
  admin := t.person('admin'); rahim := t.person('rahim'); nusrat := t.person('nusrat'); mgr1 := t.person('mgr1'); mgr2 := t.person('mgr2');
  perform t.seed_managers();
  agent := t.signup('agent2@toptailers.test', '{"name":"Agent Anika","phone":"01755555556"}');
  select id into r_agent from public.manager_roles where name = 'Customer Service Agent';
  perform t.as_service(); perform public.admin_promote_manager(agent, r_agent, admin); perform t.reset();

  -- customer: 700 characters
  perform t.as_user(rahim);
  perform t.fails(format('select public.submit_complaint(%L)', t.complaint_input(jsonb_build_object('description', repeat('x', 701)))), '700');
  j := public.submit_complaint(t.complaint_input(jsonb_build_object('description', repeat('y', 700))));
  c1 := (j ->> 'id')::uuid;
  perform t.reset();

  -- on behalf: agent / manager / admin only; customers refused; creator and customer stored separately
  perform t.as_user(rahim);
  perform t.fails(format('select public.staff_submit_complaint(%L)', t.complaint_input(jsonb_build_object('customerId', nusrat))), 'permission');
  perform t.fails($q$select public.staff_search_customers('na')$q$, 'permission');
  perform t.reset();
  perform t.as_user(agent);
  perform t.eq('agent finds customers', jsonb_array_length(public.staff_search_customers('nusrat')), 1);
  perform t.eq('short query returns nothing', jsonb_array_length(public.staff_search_customers('n')), 0);
  perform t.fails(format('select public.staff_submit_complaint(%L)', t.complaint_input('{"customerId":null}')), 'customer');
  perform t.fails(format('select public.staff_submit_complaint(%L)', t.complaint_input(jsonb_build_object('customerId', mgr1))), 'customer');
  perform t.fails(format('select public.staff_submit_complaint(%L)', t.complaint_input(jsonb_build_object('customerId', nusrat, 'description', repeat('z', 800)))), '700');
  j := public.staff_submit_complaint(t.complaint_input(jsonb_build_object('customerId', nusrat)));
  c2 := (j ->> 'id')::uuid;
  perform t.ok('creator and customer recorded separately',
    j ->> 'customerName' = 'Nusrat Jahan' and j ->> 'createdByName' = 'Agent Anika' and j ->> 'createdByRole' = 'manager');
  perform t.reset();
  perform t.as_user(nusrat);
  x := public.my_complaints();
  perform t.eq('customer owns it', jsonb_array_length(x), 1);
  perform t.ok('customer is told it was raised for them', exists (select 1 from public.notifications where user_id = nusrat and title = 'Complaint raised for you'));
  perform t.ok('customer view hides creator', not (x -> 0 ? 'createdByName'));
  perform t.reset();
  perform t.as_user(rahim);
  perform t.fails(format('select public.get_complaint(%L)', c2), 'not found');   -- not rahim's
  perform t.reset();

  -- assigned officer = first staff actor
  perform t.eq('whoever raised it for the customer owns it first', (select assigned_officer from public.complaints where id = c2), agent);
  perform t.as_user(mgr1);
  perform public.add_complaint_comment(c2, 'We are looking into it.', 'external');
  perform t.reset();
  perform t.as_user(admin);
  perform public.add_complaint_comment(c2, 'Admin note.', 'internal');
  perform t.reset();
  perform t.eq('first actor kept', (select assigned_officer from public.complaints where id = c2), agent);
  perform t.eq('customer-raised: first staff reply assigns', (select assigned_officer from public.complaints where id = c1), null);
  perform t.as_user(t.person('mgr3')); perform public.add_complaint_comment(c1, 'Hello.', 'external'); perform t.reset();
  perform t.eq('assigned on first reply', (select assigned_officer from public.complaints where id = c1), t.person('mgr3'));
  perform t.as_user(nusrat);
  perform t.eq('customer sees officer name', public.my_complaints() -> 0 ->> 'assignedOfficerName', 'Agent Anika');
  perform t.reset();

  -- 15-day visibility (shop time zone); records preserved
  perform t.as_user(mgr1);
  perform public.resolve_complaint(c2, 'closed', 'Resolved with the customer.');
  perform t.reset();
  perform t.ok('closed_at recorded', (select closed_at from public.complaints where id = c2) is not null);
  perform t.as_user(nusrat);
  perform t.eq('visible right after closure', jsonb_array_length(public.my_complaints()), 1);
  perform t.ok('detail visible', public.get_complaint(c2) is not null);
  perform t.reset();
  update public.complaints set closed_at = now() - interval '14 days' where id = c2;
  perform t.as_user(nusrat);
  perform t.eq('still visible on day 14', jsonb_array_length(public.my_complaints()), 1);
  perform t.reset();
  update public.complaints set closed_at = now() - interval '17 days' where id = c2;
  perform t.as_user(nusrat);
  perform t.eq('hidden after 15 days', jsonb_array_length(public.my_complaints()), 0);
  perform t.fails(format('select public.get_complaint(%L)', c2), 'not found');
  perform t.reset();
  perform t.as_user(mgr1);
  perform t.ok('staff still see it', public.get_complaint(c2) is not null);
  perform t.reset();
  perform t.as_user(admin);
  perform t.ok('admin list keeps the record', (public.list_complaints('closed') -> 'items')::text like '%' || c2::text || '%');
  perform t.reset();
  perform t.eq('open complaints never hide', (select count(*) from public.complaints where id = c1 and public.complaint_customer_visible(complaints))::int, 1);

  -- internal attachments only from staff (DB trigger)
  perform t.fails(format($q$insert into public.complaint_attachments(complaint_id, uploaded_by, visibility, url, public_id)
      values (%L, %L, 'internal', 'https://x/y.jpg', 'toptailers/complaints/zz1')$q$, c1, rahim), 'Only staff');
  insert into public.complaint_attachments(complaint_id, uploaded_by, visibility, url, public_id)
      values (c1, mgr1, 'internal', 'https://x/y.jpg', 'toptailers/complaints/zz2');
  raise notice 'complaint flow suite OK';
end $$;
