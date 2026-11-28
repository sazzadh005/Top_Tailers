-- Shop managers, roles, permissions, blocking, deleted managers.
do $$
declare
  admin uuid; rahim uuid; mgr1 uuid; mgr2 uuid; r_senior uuid; r_chat uuid; r_handler uuid; j jsonb; n int;
begin
  perform t.seed_people();
  admin := t.person('admin'); rahim := t.person('rahim'); mgr1 := t.person('mgr1'); mgr2 := t.person('mgr2');
  select id into r_senior from public.manager_roles where name = 'Senior Manager';
  select id into r_chat from public.manager_roles where name = 'Chat Support';
  select id into r_handler from public.manager_roles where name = 'Complaint Handler';

  -- service role (Edge Function) promotes sign-ins to managers; nobody else can
  perform t.as_user(admin);
  perform t.fails(format('select public.admin_promote_manager(%L, %L, %L)', mgr1, r_senior, admin), 'permission denied');
  perform t.reset();
  perform t.as_service();
  perform public.admin_promote_manager(mgr1, r_senior, admin);
  perform public.admin_promote_manager(mgr2, r_chat, admin);
  perform t.fails(format('select public.admin_promote_manager(%L, %L, %L)', rahim, gen_random_uuid(), admin), 'Role not found');
  perform t.reset();
  -- an admin or an existing manager cannot be promoted again
  perform t.as_service();
  perform t.fails(format('select public.admin_promote_manager(%L, %L, %L)', mgr1, r_senior, admin), 'cannot become a manager');
  perform t.reset();

  -- isolation: managers are not customers and customers are not managers
  perform t.as_user(admin);
  j := public.admin_list_managers();
  perform t.eq('manager list size', jsonb_array_length(j), 2);
  perform t.ok('manager list has no customers', not (j::text like '%rahim@example.com%'));
  j := public.admin_list_customers();
  perform t.ok('customer list has no managers', not (j::text like '%mgr1@toptailers.test%') and j::text like '%rahim@example.com%');
  perform t.reset();

  -- permissions come from the assigned role
  perform t.as_user(mgr1);
  perform t.ok('senior has complaints.act', public.has_permission('complaints.act'));
  perform t.ok('senior has chat.support', public.has_permission('chat.support'));
  perform t.reset();
  perform t.as_user(mgr2);
  perform t.ok('chat role has chat.support', public.has_permission('chat.support'));
  perform t.ok('chat role lacks complaints.act', not public.has_permission('complaints.act'));
  perform t.ok('chat role lacks complaints.internal', not public.has_permission('complaints.internal'));
  perform t.fails($q$select public.require_permission('complaints.act')$q$, 'permission');
  perform t.reset();
  perform t.as_user(rahim);
  perform t.ok('customer has no permissions', not public.has_permission('complaints.view') and not public.has_permission('chat.support'));
  perform t.fails($q$select public.require_staff()$q$, 'permission');
  perform t.reset();
  perform t.as_user(admin);
  perform t.ok('admin has every permission', public.has_permission('complaints.internal') and public.has_permission('chat.support'));
  perform t.reset();

  -- profile payload exposes role + permissions for managers only
  perform t.as_user(mgr2);
  j := public.my_profile();
  perform t.eq('manager role in profile', j ->> 'role', 'manager');
  perform t.eq('manager permissions in profile', j -> 'permissions', '["chat.support","complaints.view"]'::jsonb);
  perform t.reset();
  perform t.as_user(rahim);
  perform t.ok('customer profile has no permissions key', not (public.my_profile() ? 'permissions'));
  perform t.reset();

  -- every admin_* manager RPC is closed to managers and customers
  perform t.as_user(mgr1);
  perform t.fails('select public.admin_list_managers()', 'Only the shop admin');
  perform t.fails('select public.admin_list_manager_roles()', 'Only the shop admin');
  perform t.fails(format('select public.admin_set_manager_blocked(%L, true)', mgr2), 'Only the shop admin');
  perform t.fails(format('select public.admin_delete_manager(%L)', mgr2), 'Only the shop admin');
  perform t.fails(format('select public.admin_set_manager_role(%L, %L)', mgr1, r_senior), 'Only the shop admin');
  perform t.fails('select public.admin_list_deleted_managers()', 'Only the shop admin');
  -- (migration 16) customer listing is a module permission: Senior Manager holds it, Chat Support does not
  perform t.ok('senior manager may list customers', public.admin_list_customers() is not null);
  perform t.fails($q$update public.profiles set role = 'admin' where id = auth.uid()$q$, 'permission denied');
  perform t.fails($q$select * from public.manager_accounts$q$, 'permission denied');
  perform t.reset();
  perform t.as_user(mgr2);
  perform t.fails('select public.admin_list_customers()', 'permission');
  perform t.reset();
  perform t.as_user(rahim);
  perform t.fails('select public.admin_list_managers()', 'Only the shop admin');
  perform t.fails(format('select public.admin_set_manager_blocked(%L, true)', mgr1), 'Only the shop admin');
  perform t.reset();
  perform t.as_anon();
  perform t.fails('select public.admin_list_managers()', 'permission denied');
  perform t.reset();

  -- roles: validation, protection and reassignment
  perform t.as_user(admin);
  perform t.fails($q$select public.admin_save_manager_role('{"name":"X","permissions":[]}'::jsonb)$q$, 'role name');
  perform t.fails($q$select public.admin_save_manager_role('{"name":"Bad Role","permissions":["nope.nope"]}'::jsonb)$q$, 'Unknown permission');
  j := public.admin_save_manager_role('{"name":"Viewer","description":"Read only","permissions":["complaints.view","complaints.view"]}'::jsonb);
  perform t.eq('duplicate permissions collapse', j -> 'permissions', '["complaints.view"]'::jsonb);
  perform t.fails($q$select public.admin_save_manager_role('{"name":" viewer ","permissions":[]}'::jsonb)$q$, 'already exists');
  perform t.fails(format('select public.admin_delete_manager_role(%L)', r_senior), 'Built-in');
  perform t.fails(format('select public.admin_delete_manager_role(%L)', r_chat), 'Built-in');
  j := public.admin_save_manager_role(jsonb_build_object('id', j ->> 'id', 'name', 'Viewer', 'permissions', jsonb_build_array('complaints.view', 'chat.support')));
  perform t.eq('role edit applied', j -> 'permissions', '["chat.support","complaints.view"]'::jsonb);
  perform public.admin_set_manager_role(mgr2, (j ->> 'id')::uuid);
  perform t.fails(format('select public.admin_delete_manager_role(%L)', j ->> 'id'), 'Reassign');
  perform public.admin_set_manager_role(mgr2, r_handler);
  perform public.admin_delete_manager_role((j ->> 'id')::uuid);
  perform t.reset();
  perform t.as_user(mgr2);
  perform t.ok('role change takes effect at once', public.has_permission('complaints.act') and not public.has_permission('chat.support'));
  perform t.reset();

  -- manager profile edits
  perform t.as_user(admin);
  perform t.fails(format('select public.admin_update_manager(%L, %L, %L)', mgr2, 'A', '01722222222'), 'at least 2');
  perform t.fails(format('select public.admin_update_manager(%L, %L, %L)', mgr2, 'Manager Two', '123'), 'valid mobile');
  perform t.fails(format('select public.admin_update_manager(%L, %L, %L)', rahim, 'Rahim', '01712345678'), 'Manager not found');
  j := public.admin_update_manager(mgr2, 'Manager Deux', '01744444444');
  perform t.eq('manager renamed', j ->> 'name', 'Manager Deux');
  perform t.reset();

  -- blocking: effective immediately, reversible, only for managers
  perform t.as_user(admin);
  perform t.fails(format('select public.admin_set_manager_blocked(%L, true, %L)', rahim, 'test remark'), 'Manager not found');
  perform t.eq('blocked flag', (public.admin_set_manager_blocked(mgr2, true, 'Policy breach') ->> 'blocked')::boolean, true);
  perform t.reset();
  perform t.as_user(mgr2);
  perform t.fails('select public.my_profile()', 'blocked');
  perform t.fails('select public.require_staff()', 'blocked');
  perform t.ok('blocked manager has no permissions', not public.has_permission('complaints.view'));
  perform t.reset();
  perform t.as_user(admin);
  perform t.eq('unblock', (public.admin_set_manager_blocked(mgr2, false) ->> 'blocked')::boolean, false);
  perform t.reset();
  perform t.as_user(mgr2);
  perform t.eq('unblocked manager signs in again', public.my_profile() ->> 'role', 'manager');
  perform t.reset();

  -- delete: archived in the managers view only; customers view untouched
  perform t.as_user(admin);
  perform public.admin_delete_manager(mgr2);
  perform t.fails(format('select public.admin_delete_manager(%L)', mgr2), 'Manager not found');
  perform t.eq('managers left', jsonb_array_length(public.admin_list_managers()), 1);
  j := public.admin_list_deleted_managers();
  perform t.eq('deleted managers', jsonb_array_length(j), 1);
  perform t.eq('deleted manager name preserved', j -> 0 ->> 'name', 'Manager Deux');
  perform t.eq('deleted manager role preserved', j -> 0 ->> 'roleName', 'Complaint Handler');
  perform t.eq('deleted customers unaffected', jsonb_array_length(public.admin_list_deleted_customers()), 0);
  perform t.reset();
  select count(*) into n from auth.users where id = mgr2;
  perform t.eq('sign-in removed', n, 0);
  select count(*) into n from public.profiles where id = mgr2 and deleted_at is not null and role = 'manager';
  perform t.eq('profile retired', n, 1);

  -- a deleted customer shows up ONLY in the customers archive
  perform t.as_user(t.person('nusrat'));
  perform public.delete_my_account();
  perform t.reset();
  perform t.as_user(admin);
  perform t.eq('deleted customers show the customer', jsonb_array_length(public.admin_list_deleted_customers()), 1);
  perform t.eq('deleted managers unchanged', jsonb_array_length(public.admin_list_deleted_managers()), 1);
  perform t.ok('no customer in deleted managers', not (public.admin_list_deleted_managers()::text like '%nusrat%'));
  perform t.ok('no manager in deleted customers', not (public.admin_list_deleted_customers()::text like '%Manager%'));
  perform t.reset();
end $$;
