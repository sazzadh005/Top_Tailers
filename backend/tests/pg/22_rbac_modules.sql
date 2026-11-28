-- Module permissions, Customer Service Agent role, customer suspension, manager remarks/restore, audit trail.
do $$
declare
  admin uuid; rahim uuid; nusrat uuid; mgr1 uuid; mgr2 uuid; mgr3 uuid; agent uuid; r_agent uuid; r_clerk uuid; j jsonb; n int; v_del uuid; v_new uuid;
begin
  perform t.seed_people();
  admin := t.person('admin'); rahim := t.person('rahim'); nusrat := t.person('nusrat');
  mgr1 := t.person('mgr1'); mgr2 := t.person('mgr2'); mgr3 := t.person('mgr3');
  perform t.seed_managers();
  insert into public.orders(id, reference, user_id, customer_name, contact_phone, shipping_address, subtotal_minor, total_minor)
    values ('00000000-0000-0000-0000-0000000000a1', 'TT-RBAC-1', rahim, 'Rahim Uddin', '01712345678', 'Gazipur', 5000, 5000);
  insert into public.payments(order_id, method, provider, amount_minor) values ('00000000-0000-0000-0000-0000000000a1', 'cod', 'none', 5000);
  agent := t.signup('agent@toptailers.test', '{"name":"Agent Anika","phone":"01755555555"}');
  select id into r_agent from public.manager_roles where name = 'Customer Service Agent';
  perform t.ok('agent role exists and is built in', r_agent is not null and (select is_system from public.manager_roles where id = r_agent));
  perform t.as_service();
  perform public.admin_promote_manager(agent, r_agent, admin);
  perform t.reset();

  -- agent: complaints + chat + customer lookup, nothing else
  perform t.as_user(agent);
  perform t.ok('agent complaints.act', public.has_permission('complaints.act'));
  perform t.ok('agent chat.support', public.has_permission('chat.support'));
  perform t.ok('agent customers.view', public.has_permission('customers.view'));
  perform t.ok('agent lacks orders.view', not public.has_permission('orders.view'));
  perform t.ok('agent lacks products.create', not public.has_permission('products.create'));
  perform t.ok('agent lacks discounts.manage', not public.has_permission('discounts.manage'));
  perform t.ok('agent lacks customers.suspend', not public.has_permission('customers.suspend'));
  perform t.fails($q$select public.admin_list_managers()$q$, 'shop admin');
  perform t.fails($q$select public.admin_list_manager_roles()$q$, 'shop admin');
  perform t.fails($q$select public.admin_list_deleted_managers()$q$, 'shop admin');
  perform t.fails($q$select public.admin_list_account_actions()$q$, 'shop admin');
  perform t.fails($q$select public.admin_delete_manager(gen_random_uuid(), 'x')$q$, 'shop admin');
  perform t.fails($q$select public.admin_set_customer_suspended(gen_random_uuid(), true, 'abc')$q$, 'permission');
  perform t.fails($q$select public.admin_list_vouchers()$q$, 'permission');
  perform t.fails($q$select public.admin_all_feedback()$q$, 'permission');
  perform t.fails($q$select public.admin_save_product('{"code":"ABC-1"}')$q$, 'permission');
  perform t.ok('agent can list customers', jsonb_array_length(public.admin_list_customers()) >= 2);
  perform t.reset();

  -- Chat Support manager (no module permissions): every module RPC is refused
  perform t.as_user(mgr2);
  perform t.fails($q$select public.admin_list_customers()$q$, 'permission');
  perform t.fails($q$select public.admin_all_restocks()$q$, 'permission');
  perform t.fails($q$select public.admin_is_code_taken('ABC-1', null)$q$, 'permission');
  perform t.reset();

  -- A custom role grants exactly what it lists (and only real permissions)
  perform t.as_user(admin);
  j := public.admin_save_manager_role('{"name":"Order Clerk","description":"orders only","permissions":["orders.view","orders.update"]}');
  r_clerk := (j ->> 'id')::uuid;
  perform t.reset();
  perform t.as_user(mgr3);   -- Complaint Handler: unchanged
  perform t.ok('handler keeps complaints', public.has_permission('complaints.act') and not public.has_permission('orders.view'));
  perform t.eq('handler sees no customer orders', jsonb_array_length(public.search_orders('')), 0);
  perform t.reset();
  perform t.as_user(admin);
  perform public.admin_set_manager_role(mgr3, r_clerk);
  perform t.reset();
  perform t.as_user(mgr3);
  perform t.eq('clerk sees the order', jsonb_array_length(public.search_orders('')), 1);
  perform t.ok('clerk opens it', public.get_order('00000000-0000-0000-0000-0000000000a1') is not null);
  perform public.update_order_status('00000000-0000-0000-0000-0000000000a1', 'confirmed');
  perform t.fails($q$select public.admin_refund_order(gen_random_uuid(), 'x')$q$, 'permission');
  perform t.fails($q$select public.admin_list_customers()$q$, 'permission');
  perform t.reset();
  perform t.as_user(admin);
  perform t.fails($q$select public.admin_save_manager_role('{"name":"Bad","permissions":["orders.fly"]}')$q$, 'Unknown permission');
  perform t.reset();

  -- Customers cannot reach any staff RPC
  perform t.as_user(rahim);
  perform t.fails($q$select public.admin_list_customers()$q$, 'permission');
  perform t.fails($q$select public.admin_set_customer_suspended(gen_random_uuid(), true, 'abc')$q$, 'permission');
  perform t.reset();

  -- ===== customer suspension =====
  perform t.as_user(admin);
  perform t.fails(format('select public.admin_set_customer_suspended(%L, true, '''')', nusrat), 'remark');
  perform t.fails(format('select public.admin_set_customer_suspended(%L, true, %L)', mgr1, 'abuse'), 'Customer not found');
  perform t.fails(format('select public.admin_set_customer_suspended(%L, true, %L)', admin, 'abuse'), 'Customer not found');
  j := public.admin_set_customer_suspended(nusrat, true, 'Repeated abusive messages');
  perform t.ok('suspended flag', (j ->> 'suspended')::boolean and j ->> 'suspendedReason' = 'Repeated abusive messages');
  perform t.ok('list shows suspended', exists (select 1 from jsonb_array_elements(public.admin_list_customers()) e
                                                where e ->> 'id' = nusrat::text and (e ->> 'suspended')::boolean));
  perform t.reset();
  perform t.as_user(nusrat);
  perform t.fails($q$select public.my_complaints()$q$, 'blocked');
  perform t.reset();
  perform t.as_user(admin);
  j := public.admin_set_customer_suspended(nusrat, false, 'Appealed, verified');
  perform t.ok('reactivated', not (j ->> 'suspended')::boolean);
  perform t.reset();
  perform t.as_user(nusrat);
  perform t.ok('works again', public.my_complaints() is not null);
  perform t.reset();
  -- a manager given customers.suspend may suspend; the audit trail records who and why
  perform t.as_user(admin);
  perform public.admin_save_manager_role(jsonb_build_object('id', r_clerk, 'name', 'Order Clerk',
      'permissions', jsonb_build_array('customers.view', 'customers.suspend')));
  perform t.reset();
  perform t.as_user(mgr3);
  perform public.admin_set_customer_suspended(nusrat, true, 'Chargeback fraud');
  perform t.fails($q$select public.admin_list_account_actions()$q$, 'shop admin');   -- audit is admin-only
  perform t.reset();
  perform t.as_user(admin);
  perform public.admin_set_customer_suspended(nusrat, false, '');
  j := public.admin_list_account_actions(nusrat);
  perform t.eq('audit rows for customer', jsonb_array_length(j), 4);
  perform t.ok('audit has actor + remark', j::text like '%Manager Three%' and j::text like '%Chargeback fraud%');
  perform t.reset();

  -- ===== manager suspend / delete / restore with remarks =====
  perform t.as_user(admin);
  perform t.fails(format('select public.admin_set_manager_blocked(%L, true, '''')', mgr2), 'remark');
  j := public.admin_set_manager_blocked(mgr2, true, 'Left the company');
  perform t.ok('manager suspended with remark', (j ->> 'blocked')::boolean and j ->> 'blockedReason' = 'Left the company');
  j := public.admin_set_manager_blocked(mgr2, false, '');
  perform t.ok('manager reactivated', not (j ->> 'blocked')::boolean);
  perform public.admin_delete_manager(mgr2, 'Resigned');
  j := public.admin_list_deleted_managers();
  perform t.ok('deleted list canRestore', (j -> 0 ->> 'canRestore')::boolean and j -> 0 ->> 'remarks' = 'Resigned');
  v_del := (j -> 0 ->> 'id')::uuid;
  perform t.reset();
  perform t.as_user(admin);
  perform t.fails(format('select public.admin_get_deleted_manager(%L)', v_del), 'permission');   -- service role only
  perform t.reset();
  perform t.reset();
  v_new := t.signup('mgr2-again@toptailers.test', '{"name":"Manager Two","phone":"01722222222"}');
  perform t.as_service();
  j := public.admin_get_deleted_manager(v_del);
  perform t.ok('restore info', j ->> 'roleName' = 'Chat Support' and j ->> 'roleId' is not null);
  perform public.admin_promote_manager(v_new, (j ->> 'roleId')::uuid, admin);
  perform public.admin_mark_manager_restored(v_del, v_new, admin, 'Rehired');
  perform t.fails(format('select public.admin_get_deleted_manager(%L)', v_del), 'already been restored');
  perform t.fails(format('select public.admin_mark_manager_restored(%L, %L, %L)', v_del, v_new, admin), 'already been restored');
  perform t.reset();
  perform t.as_user(admin);
  j := public.admin_list_account_actions(null, 50);
  perform t.ok('audit has delete + restore', j::text like '%"delete"%' and j::text like '%"restore"%' and j::text like '%Rehired%');
  perform t.ok('deleted list marks restored', not (public.admin_list_deleted_managers() -> 0 ->> 'canRestore')::boolean);
  perform t.reset();
  perform t.as_user(v_new);
  perform t.ok('restored manager has role permissions', public.has_permission('chat.support'));
  perform t.reset();

  -- admin still holds everything
  perform t.as_user(admin);
  perform t.ok('admin has every permission', (select bool_and(public.has_permission(e ->> 'key')) from jsonb_array_elements(public.admin_list_permissions()) e));
  perform t.reset();
  raise notice 'rbac modules suite OK';
end $$;
