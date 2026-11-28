-- Migration 16: module permissions, Customer Service Agent role, customer suspension,
-- manager remarks / restore, and an audit trail for sensitive account actions.
-- Backward compatible: existing permission keys, roles and RPC signatures keep working; the admin
-- holds every permission so admin behaviour is unchanged.

-- ===== permission catalogue: only permissions that an RPC below actually enforces =====
insert into public.permissions(key, label, description) values
  ('orders.view',      'View orders',          'Open and search customer orders.'),
  ('orders.update',    'Update order status',  'Move an order through its statuses.'),
  ('orders.manage',    'Cancel / refund orders','Cancel orders and refund payments.'),
  ('customers.view',   'View customers',       'See the customer list, profiles and deleted customers.'),
  ('customers.update', 'Update customer data', 'Edit customer measurements.'),
  ('customers.suspend','Suspend customers',    'Suspend and reactivate customer accounts (with a remark).'),
  ('discounts.view',   'View discounts',       'See vouchers and customer discounts.'),
  ('discounts.manage', 'Manage discounts',     'Create, edit, disable and delete vouchers and customer discounts.'),
  ('products.create',  'Create products',      'Add new products.'),
  ('products.update',  'Edit products',        'Edit existing products and check product codes.'),
  ('products.delete',  'Delete products',      'Delete products.'),
  ('inbox.view',       'View feedback inbox',  'See feedback, restock requests and suggestions.'),
  ('inbox.manage',     'Handle restock/suggestions','Change the status of restock requests and suggestions.')
on conflict (key) do nothing;

-- Built-in roles: Senior Manager gets everything staff-facing except administration itself.
update public.manager_roles set permissions = (select array_agg(key order by key) from public.permissions)
 where name = 'Senior Manager' and is_system;

insert into public.manager_roles(name, description, permissions, is_system) values
  ('Customer Service Agent',
   'Handles complaints and live support chat and can look customers up. No order, product, discount or admin rights.',
   array['complaints.view','complaints.act','complaints.internal','chat.support','customers.view'], true)
on conflict (lower(btrim(name))) do nothing;

-- ===== audit trail for sensitive account actions =====
create table public.account_actions (
  id uuid primary key default gen_random_uuid(),
  actor_id uuid,
  actor_name text not null default '',
  target_id uuid not null,
  target_name text not null default '',
  target_kind text not null check (target_kind in ('manager', 'customer')),
  action text not null check (action in ('suspend', 'reactivate', 'delete', 'restore', 'create', 'role_change')),
  remarks text not null default '',
  created_at timestamptz not null default now()
);
create index account_actions_target_idx on public.account_actions (target_id, created_at desc);
create index account_actions_kind_idx on public.account_actions (target_kind, created_at desc);
alter table public.account_actions enable row level security;   -- no policies: read through admin_list_account_actions
revoke all on public.account_actions from public, anon, authenticated;
grant all on public.account_actions to service_role;

create function public.log_account_action(p_target uuid, p_kind text, p_action text, p_remarks text)
returns void language plpgsql security definer set search_path = public as $$
begin
  insert into public.account_actions(actor_id, actor_name, target_id, target_name, target_kind, action, remarks)
  values (auth.uid(),
          coalesce((select name from public.profiles where id = auth.uid()), ''),
          p_target,
          coalesce((select name from public.profiles where id = p_target),
                   (select name from public.deleted_managers where original_user_id = p_target), ''),
          p_kind, p_action, left(btrim(coalesce(p_remarks, '')), 500));
end $$;
revoke all on function public.log_account_action(uuid, text, text, text) from public, anon, authenticated;

create function public.admin_list_account_actions(p_target uuid default null, p_limit integer default 100)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public.require_admin();
  return coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'actorName', a.actor_name, 'targetId', a.target_id,
      'targetName', a.target_name, 'targetKind', a.target_kind, 'action', a.action, 'remarks', a.remarks,
      'createdAt', a.created_at) order by a.created_at desc)
    from (select * from public.account_actions where p_target is null or target_id = p_target
           order by created_at desc limit least(greatest(coalesce(p_limit, 100), 1), 500)) a), '[]'::jsonb);
end $$;

-- ===== deleted managers: remarks + restore bookkeeping =====
alter table public.deleted_managers
  add column if not exists remarks text not null default '',
  add column if not exists restored_at timestamptz,
  add column if not exists restored_user_id uuid;

-- ===== manager block / reactivate: remarks are mandatory when suspending =====
create or replace function public.admin_set_manager_blocked(p_manager uuid, p_blocked boolean, p_reason text default '')
returns jsonb language plpgsql security definer set search_path = public as $$
declare p public.profiles%rowtype; v_reason text := left(btrim(coalesce(p_reason, '')), 300);
begin
  perform public.require_admin();
  if p_blocked and char_length(v_reason) < 3 then
    raise exception 'Enter a remark explaining why this manager is being suspended.' using errcode = 'P0001', hint = 'REMARK_REQUIRED';
  end if;
  update public.profiles
     set blocked_at = case when p_blocked then coalesce(blocked_at, now()) else null end,
         blocked_reason = case when p_blocked then v_reason else null end
   where id = p_manager and role = 'manager' and deleted_at is null returning * into p;
  if not found then
    raise exception 'Manager not found.' using errcode = 'P0001', hint = 'MANAGER_NOT_FOUND';
  end if;
  perform public.log_account_action(p_manager, 'manager', case when p_blocked then 'suspend' else 'reactivate' end, v_reason);
  return public.manager_json(p);
end $$;

-- ===== manager delete: optional remarks, kept with the archive and the audit trail =====
drop function public.admin_delete_manager(uuid);
create function public.admin_delete_manager(p_manager uuid, p_remarks text default '') returns void
language plpgsql security definer set search_path = public as $$
declare
  v_admin uuid := public.require_admin();
  p public.profiles%rowtype; v_role text; v_perms text[]; v_rem text := left(btrim(coalesce(p_remarks, '')), 500);
begin
  select * into p from public.profiles where id = p_manager and role = 'manager' and deleted_at is null for update;
  if not found then
    raise exception 'Manager not found.' using errcode = 'P0001', hint = 'MANAGER_NOT_FOUND';
  end if;
  select r.name, r.permissions into v_role, v_perms from public.manager_accounts ma
    join public.manager_roles r on r.id = ma.role_id where ma.user_id = p_manager;
  insert into public.deleted_managers(original_user_id, name, email, phone, role_name, permissions, was_blocked,
      account_created_at, deleted_by, remarks)
  values (p_manager, p.name, p.email, p.phone, v_role, coalesce(v_perms, '{}'), p.blocked_at is not null, p.created_at, v_admin, v_rem)
  on conflict (original_user_id) do update
     set name = excluded.name, email = excluded.email, phone = excluded.phone, role_name = excluded.role_name,
         permissions = excluded.permissions, was_blocked = excluded.was_blocked, deleted_at = now(),
         deleted_by = excluded.deleted_by, remarks = excluded.remarks, restored_at = null, restored_user_id = null;
  perform public.log_account_action(p_manager, 'manager', 'delete', v_rem);
  perform set_config('app.retiring_profile', 'on', true);
  update public.profiles
     set name = 'Deleted manager', email = 'deleted-' || p_manager::text || '@deleted.invalid',
         phone = '', address = '', deleted_at = now(), blocked_at = null, blocked_reason = null
   where id = p_manager;
  perform set_config('app.retiring_profile', 'off', true);
  delete from public.manager_accounts where user_id = p_manager;
  delete from public.notifications where user_id = p_manager;
  delete from auth.users where id = p_manager;
end $$;

create or replace function public.admin_list_deleted_managers() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.require_admin();
  return coalesce((select jsonb_agg(jsonb_build_object(
      'id', d.id, 'originalUserId', d.original_user_id, 'name', d.name, 'email', d.email, 'phone', d.phone,
      'roleName', d.role_name, 'permissions', to_jsonb(d.permissions), 'wasBlocked', d.was_blocked,
      'accountCreatedAt', d.account_created_at, 'deletedAt', d.deleted_at, 'remarks', d.remarks,
      'restoredAt', d.restored_at, 'canRestore', d.restored_at is null) order by d.deleted_at desc)
    from public.deleted_managers d), '[]'::jsonb);
end $$;

-- Restore = a NEW sign-in for the same person (the old auth user is gone); the old profile stays archived so
-- complaint / chat history keeps its original attribution. The Edge Function (service role) drives this.
create function public.admin_get_deleted_manager(p_deleted uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare d public.deleted_managers%rowtype;
begin
  select * into d from public.deleted_managers where id = p_deleted;
  if not found then
    raise exception 'Deleted manager not found.' using errcode = 'P0001', hint = 'MANAGER_NOT_FOUND';
  end if;
  if d.restored_at is not null then
    raise exception 'This manager has already been restored.' using errcode = 'P0001', hint = 'MANAGER_ALREADY_RESTORED';
  end if;
  return jsonb_build_object('id', d.id, 'name', d.name, 'email', d.email, 'phone', d.phone, 'roleName', d.role_name,
    'roleId', (select r.id from public.manager_roles r where r.name = d.role_name));
end $$;

create function public.admin_mark_manager_restored(p_deleted uuid, p_new_user uuid, p_admin uuid, p_remarks text default '')
returns void language plpgsql security definer set search_path = public as $$
begin
  update public.deleted_managers set restored_at = now(), restored_user_id = p_new_user
   where id = p_deleted and restored_at is null;
  if not found then
    raise exception 'This manager has already been restored.' using errcode = 'P0001', hint = 'MANAGER_ALREADY_RESTORED';
  end if;
  insert into public.account_actions(actor_id, actor_name, target_id, target_name, target_kind, action, remarks)
  values (p_admin, coalesce((select name from public.profiles where id = p_admin), ''), p_new_user,
          coalesce((select name from public.profiles where id = p_new_user), ''), 'manager', 'restore',
          left(btrim(coalesce(p_remarks, '')), 500));
end $$;

-- ===== customers: suspend / reactivate (reuses profiles.blocked_*, already enforced by require_user) =====
create function public.admin_set_customer_suspended(p_customer uuid, p_suspended boolean, p_remarks text default '')
returns jsonb language plpgsql security definer set search_path = public as $$
declare p public.profiles%rowtype; v_rem text := left(btrim(coalesce(p_remarks, '')), 300);
begin
  perform public.require_permission('customers.suspend');
  if p_suspended and char_length(v_rem) < 3 then
    raise exception 'Enter a remark explaining why this customer is being suspended.' using errcode = 'P0001', hint = 'REMARK_REQUIRED';
  end if;
  update public.profiles
     set blocked_at = case when p_suspended then coalesce(blocked_at, now()) else null end,
         blocked_reason = case when p_suspended then v_rem else null end
   where id = p_customer and role = 'customer' and deleted_at is null returning * into p;
  if not found then
    raise exception 'Customer not found.' using errcode = 'P0001', hint = 'CUSTOMER_NOT_FOUND';
  end if;
  perform public.log_account_action(p_customer, 'customer', case when p_suspended then 'suspend' else 'reactivate' end, v_rem);
  return public.user_json(p) || jsonb_build_object('suspended', p.blocked_at is not null,
      'suspendedAt', p.blocked_at, 'suspendedReason', p.blocked_reason);
end $$;

-- Customer list now reports the suspension state (additive keys).
create or replace function public.admin_list_customers() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.require_permission('customers.view');
  return coalesce((
    select jsonb_agg(public.user_json(p) || jsonb_build_object(
        'suspended', p.blocked_at is not null, 'suspendedAt', p.blocked_at, 'suspendedReason', p.blocked_reason,
        'orderCount', (select count(*) from public.orders o where o.user_id = p.id and not o.awaiting_payment),
        -- Lifetime Spending: Completed orders with confirmed payment only.
        'lifetimeSpendingMinor', coalesce((select sum(o.total_minor) from public.orders o
            join public.payments pm on pm.order_id = o.id
           where o.user_id = p.id and o.status = 'completed' and pm.status = 'successful'), 0))
        order by p.created_at desc)
    from public.profiles p where p.role = 'customer' and p.deleted_at is null), '[]'::jsonb);
end $$;

-- ===== existing admin functions: gated by module permission instead of "admin only" =====
-- Bodies are copied unchanged from their latest definition; ONLY the authorization check differs.
-- The admin holds every permission, so admin behaviour is identical to before.

-- admin_all_feedback (from 20261020000004)
create or replace function public.admin_all_feedback() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.require_permission('inbox.view');
  return coalesce((select jsonb_agg(public.feedback_json(f, pr.name, f.user_id::text) order by f.created_at desc)
                    from public.feedback f join public.profiles pr on pr.id = f.user_id), '[]'::jsonb);
end $$;



-- admin_all_restocks (from 20261020000004)
create or replace function public.admin_all_restocks() returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public.require_permission('inbox.view');
  return coalesce((select jsonb_agg(public.restock_json(r, pr.name) order by r.created_at desc)
    from public.restock_requests r join public.profiles pr on pr.id = r.user_id), '[]'::jsonb);
end $$;


-- admin_all_suggestions (from 20261020000004)
create or replace function public.admin_all_suggestions() returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public.require_permission('inbox.view');
  return coalesce((select jsonb_agg(public.suggestion_json(s, pr.name) order by s.created_at desc)
    from public.suggestions s join public.profiles pr on pr.id = s.user_id), '[]'::jsonb);
end $$;


-- set_restock_status (from 20261020000004)
create or replace function public.set_restock_status(p_id uuid, p_status text) returns void language plpgsql security definer set search_path = public as $$
begin
  perform public.require_permission('inbox.manage');
  if p_status not in ('received','underReview','planned','declined') then raise exception 'Unknown status.' using errcode = 'P0001'; end if;
  update public.restock_requests set status = p_status where id = p_id;
  if not found then raise exception 'Request not found.' using errcode = 'P0001', hint = 'REQUEST_NOT_FOUND'; end if;
end $$;


-- set_suggestion_status (from 20261020000004)
create or replace function public.set_suggestion_status(p_id uuid, p_status text) returns void language plpgsql security definer set search_path = public as $$
begin
  perform public.require_permission('inbox.manage');
  if p_status not in ('received','underReview','planned','declined') then raise exception 'Unknown status.' using errcode = 'P0001'; end if;
  update public.suggestions set status = p_status where id = p_id;
  if not found then raise exception 'Request not found.' using errcode = 'P0001', hint = 'REQUEST_NOT_FOUND'; end if;
end $$;


-- admin_delete_product (from 20261020000004)
create or replace function public.admin_delete_product(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public.require_permission('products.delete');
  update public.products set deleted_at = now() where id = p_id and deleted_at is null;
end $$;



-- admin_is_code_taken (from 20261020000004)
create or replace function public.admin_is_code_taken(p_code text, p_except uuid default null) returns boolean
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.require_permission('products.update');
  return exists (select 1 from public.products where code = upper(btrim(coalesce(p_code, ''))) and id is distinct from p_except);
end $$;



-- admin_delete_voucher (from 20261110000008)
create or replace function public.admin_delete_voucher(p_code text) returns void
language plpgsql security definer set search_path = public as $$
declare v_code text := upper(btrim(coalesce(p_code, '')));
begin
  perform public.require_permission('discounts.manage');
  update public.promo_banners set voucher_code = null where voucher_code = v_code;
  delete from public.vouchers where code = v_code;
end $$;


-- admin_save_voucher (from 20261110000008)
create or replace function public.admin_save_voucher(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_code text := upper(btrim(coalesce(p ->> 'code', ''))); v_kind text := p ->> 'kind';
  v_val integer := nullif(p ->> 'value', '')::integer; v_cats text[]; v public.vouchers%rowtype;
  v_pids uuid[]; v_cids uuid[]; v_new boolean := coalesce((p ->> 'isNew')::boolean, false);
  v_exists boolean;
begin
  perform public.require_permission('discounts.manage');
  if v_code !~ '^[A-Z0-9_-]{3,24}$' then raise exception 'Voucher codes use letters, numbers, - or _ only' using errcode = 'P0001'; end if;
  if v_kind not in ('percent', 'fixed') then raise exception 'Choose a percentage or a fixed amount.' using errcode = 'P0001'; end if;
  if v_val is null or v_val <= 0 then raise exception 'Enter a value greater than 0' using errcode = 'P0001'; end if;
  if v_kind = 'percent' and v_val > 99 then raise exception 'Percentage must be between 1 and 99' using errcode = 'P0001'; end if;
  v_cats := coalesce(array(select jsonb_array_elements_text(coalesce(p -> 'categories', '[]'::jsonb))), '{}');
  if exists (select 1 from unnest(v_cats) c where c not in ('Fabrics','Readymade','Tailoring','Accessories')) then
    raise exception 'Unknown category.' using errcode = 'P0001';
  end if;

  begin
    v_pids := coalesce(array(select distinct x::uuid from jsonb_array_elements_text(coalesce(p -> 'productIds', '[]'::jsonb)) x), '{}');
    v_cids := coalesce(array(select distinct x::uuid from jsonb_array_elements_text(coalesce(p -> 'customerIds', '[]'::jsonb)) x), '{}');
  exception when invalid_text_representation then
    raise exception 'The selected products or customers are not valid.' using errcode = 'P0001';
  end;
  if (select count(*) from public.products pr where pr.id = any (v_pids) and pr.deleted_at is null) <> cardinality(v_pids) then
    raise exception 'One or more selected products no longer exist.' using errcode = 'P0001';
  end if;
  if (select count(*) from public.profiles pf where pf.id = any (v_cids) and pf.role = 'customer') <> cardinality(v_cids) then
    raise exception 'One or more selected customers no longer exist.' using errcode = 'P0001';
  end if;

  select exists (select 1 from public.vouchers where code = v_code) into v_exists;
  if v_new and v_exists then raise exception 'A coupon with this code already exists.' using errcode = 'P0001'; end if;
  if not v_new and not v_exists then raise exception 'This coupon no longer exists.' using errcode = 'P0001'; end if;

  insert into public.vouchers(code, title, kind, value, expires_at, categories, product_ids, customer_ids, is_active, is_public)
  values (v_code, coalesce(nullif(btrim(p ->> 'title'), ''), v_code), v_kind, v_val, nullif(p ->> 'expiresAt', '')::timestamptz, v_cats,
          v_pids, v_cids, coalesce((p ->> 'isActive')::boolean, true),
          coalesce((p ->> 'isPublic')::boolean, false) and cardinality(v_cids) = 0)
  on conflict (code) do update set title = excluded.title, kind = excluded.kind, value = excluded.value,
        expires_at = excluded.expires_at, categories = excluded.categories, product_ids = excluded.product_ids,
        customer_ids = excluded.customer_ids, is_active = excluded.is_active, is_public = excluded.is_public
  returning * into v;
  return public.voucher_json(v);
end $$;


-- admin_set_voucher_active (from 20261020000004)
create or replace function public.admin_set_voucher_active(p_code text, p_active boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public.require_permission('discounts.manage');
  update public.vouchers set is_active = p_active where code = upper(btrim(p_code));
end $$;



-- admin_list_vouchers (from 20261020000004)
create or replace function public.admin_list_vouchers() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.require_permission('discounts.view');
  return coalesce((select jsonb_agg(public.voucher_json(v) order by v.code) from public.vouchers v), '[]'::jsonb);
end $$;



-- admin_list_customer_discounts (from 20261020000004)
create or replace function public.admin_list_customer_discounts() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.require_permission('discounts.view');
  return coalesce((select jsonb_agg(public.customer_discount_json(d)) from public.customer_discounts d), '[]'::jsonb);
end $$;



-- admin_remove_customer_discount (from 20261020000004)
create or replace function public.admin_remove_customer_discount(p_customer uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public.require_permission('discounts.manage');
  delete from public.customer_discounts where customer_id = p_customer;
end $$;



-- admin_save_customer_discount (from 20261020000004)
create or replace function public.admin_save_customer_discount(p_customer uuid, p_kind text, p_value integer, p_active boolean, p_note text default '') returns jsonb
language plpgsql security definer set search_path = public as $$
declare d public.customer_discounts%rowtype;
begin
  perform public.require_permission('discounts.manage');
  if not exists (select 1 from public.profiles where id = p_customer and role = 'customer') then
    raise exception 'Customer not found.' using errcode = 'P0001', hint = 'ACCOUNT_NOT_FOUND';
  end if;
  if p_kind not in ('percent', 'fixed') then
    raise exception 'Choose a percentage or a fixed amount.' using errcode = 'P0001';
  end if;
  if p_value is null or p_value <= 0 then
    raise exception 'Enter a value greater than 0' using errcode = 'P0001', hint = 'DISCOUNT_INVALID';
  end if;
  if p_kind = 'percent' and p_value > 99 then
    raise exception 'Percentage must be between 1 and 99' using errcode = 'P0001', hint = 'DISCOUNT_INVALID';
  end if;
  insert into public.customer_discounts(customer_id, kind, value, active, note, updated_at)
  values (p_customer, p_kind, p_value, coalesce(p_active, true), btrim(coalesce(p_note, '')), now())
  on conflict (customer_id) do update set kind = excluded.kind, value = excluded.value, active = excluded.active,
        note = excluded.note, updated_at = now()
  returning * into d;
  return public.customer_discount_json(d);
end $$;



-- admin_list_deleted_customers (from 20261108000007)
create or replace function public.admin_list_deleted_customers() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.require_permission('customers.view');
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', d.id, 'originalUserId', d.original_user_id, 'name', d.name, 'email', d.email, 'phone', d.phone,
      'address', d.address, 'profileImage', d.profile_image_url, 'measurements', d.measurements,
      'customerDiscount', d.customer_discount, 'orderCount', d.order_count,
      'lifetimeSpendingMinor', d.lifetime_spending_minor, 'accountCreatedAt', d.account_created_at,
      'deletedAt', d.deleted_at) order by d.deleted_at desc)
    from public.deleted_customers d), '[]'::jsonb);
end $$;


-- admin_refund_order (from 20261108000007)
create or replace function public.admin_refund_order(p_order_id uuid, p_reference text default '', p_note text default '') returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_admin uuid := public.require_permission('orders.manage');
  o public.orders%rowtype; pm public.payments%rowtype; v_name text;
  v_ref text := btrim(coalesce(p_reference, '')); v_note text := btrim(coalesce(p_note, ''));
begin
  if char_length(v_ref) > 100 then
    raise exception 'The refund reference is too long.' using errcode = 'P0001', hint = 'REFUND_INVALID';
  end if;
  if char_length(v_note) > 300 then
    raise exception 'Please keep the refund note under 300 characters.' using errcode = 'P0001', hint = 'REFUND_INVALID';
  end if;
  select * into o from public.orders where id = p_order_id and not awaiting_payment for update;
  if not found then
    raise exception 'Order not found.' using errcode = 'P0001', hint = 'ORDER_NOT_FOUND';
  end if;
  if o.status <> 'cancelled' then
    raise exception 'Only cancelled orders can be refunded.' using errcode = 'P0001', hint = 'REFUND_NOT_ALLOWED';
  end if;
  select * into pm from public.payments where order_id = o.id for update;
  if pm.status = 'refunded' then
    raise exception 'This order has already been refunded.' using errcode = 'P0001', hint = 'REFUND_ALREADY_DONE';
  end if;
  if pm.method <> 'online' or pm.status <> 'successful' then
    raise exception 'There is no paid online payment to refund for this order.' using errcode = 'P0001', hint = 'REFUND_NOT_ALLOWED';
  end if;
  select name into v_name from public.profiles where id = v_admin;
  insert into public.refunds(order_id, payment_id, amount_minor, reference, note, refunded_by, refunded_by_name)
  values (o.id, pm.id, pm.amount_minor, v_ref, v_note, v_admin, coalesce(v_name, 'Shop Admin'));
  update public.payments set status = 'refunded', needs_review = false, review_reason = null where id = pm.id;
  perform public.notify(o.user_id, 'Refund processed',
    'The shop has refunded BDT ' || (pm.amount_minor / 100)::text || '.' || lpad((pm.amount_minor % 100)::text, 2, '0')
    || ' for your cancelled order ' || o.reference || '.');
  return public.order_json(o);
end $$;


-- cancel_order (from 20261108000007)
create or replace function public.cancel_order(p_order_id uuid, p_reason text, p_note text default '') returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := public.require_user();
  v_admin boolean := public.has_permission('orders.manage');
  v_name text; o public.orders%rowtype; v_paid boolean; v_reason text := btrim(coalesce(p_reason, ''));
  v_note text := btrim(coalesce(p_note, ''));
begin
  select * into o from public.orders where id = p_order_id for update;
  if not found or o.awaiting_payment then
    raise exception 'Order not found.' using errcode = 'P0001', hint = 'ORDER_NOT_FOUND';
  end if;
  if o.status = 'cancelled' then
    raise exception 'This order has already been cancelled.' using errcode = 'P0001', hint = 'ORDER_ALREADY_CANCELLED';
  end if;
  if v_reason = '' then
    raise exception 'Please give a cancellation reason.' using errcode = 'P0001', hint = 'REASON_REQUIRED';
  end if;
  if v_reason = 'Other' and char_length(v_note) < 5 then
    raise exception 'Please describe the reason.' using errcode = 'P0001', hint = 'REASON_REQUIRED';
  end if;
  if v_admin then
    if o.status not in ('pending', 'confirmed') then
      raise exception 'Only Pending or Confirmed orders can be cancelled.' using errcode = 'P0001', hint = 'ORDER_NOT_CANCELLABLE';
    end if;
  else
    if o.user_id <> v_uid then
      raise exception 'You can only cancel your own orders.' using errcode = '42501', hint = 'FORBIDDEN';
    end if;
    if o.status <> 'pending' then
      raise exception 'You can cancel an order only while it is Pending.' using errcode = 'P0001', hint = 'ORDER_NOT_CANCELLABLE';
    end if;
  end if;

  select name into v_name from public.profiles where id = v_uid;
  select (status = 'successful') into v_paid from public.payments where order_id = o.id;

  insert into public.cancellations(order_id, cancelled_by, cancelled_by_user, cancelled_by_name, reason, note, paid_at_cancellation)
  values (o.id, case when v_admin then 'shopAdmin' else 'customer' end, v_uid, v_name, v_reason, v_note, coalesce(v_paid, false));

  update public.orders set status = 'cancelled' where id = o.id returning * into o;
  update public.payments set status = 'cancelled' where order_id = o.id and method = 'online' and status = 'pending';
  update public.payment_attempts set status = 'cancelled' where order_id = o.id and status = 'initiated';
  if coalesce(v_paid, false) then
    update public.payments set needs_review = true, review_reason = 'Order cancelled after payment; the refund is due to the customer.'
     where order_id = o.id;
  end if;

  perform public.notify(o.user_id, 'Order cancelled',
    case when v_admin then 'Your order ' || o.reference || ' was cancelled by the shop. Reason: ' || v_reason || '.'
         else 'Your order ' || o.reference || ' has been cancelled.' end
    || case when coalesce(v_paid, false) then ' Your payment will be refunded by the shop.' else '' end);
  return public.order_json(o);
end $$;



-- get_order (from 20261108000007)
create or replace function public.get_order(p_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare o public.orders%rowtype;
begin
  perform public.require_user();
  select * into o from public.orders where id = p_id
     and (user_id = auth.uid() or (public.has_permission('orders.view') and not awaiting_payment));
  if not found then
    raise exception 'Order not found.' using errcode = 'P0001', hint = 'ORDER_NOT_FOUND';
  end if;
  return public.order_json(o);
end $$;



-- search_orders (from 20261108000007)
create or replace function public.search_orders(
  p_text text default '', p_status text default null, p_payment_status text default null,
  p_from date default null, p_to date default null, p_limit integer default 100, p_offset integer default 0
) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_uid uuid := public.require_user(); v_admin boolean := public.has_permission('orders.view');
  v_tokens text[]; v_limit integer := least(greatest(coalesce(p_limit, 100), 1), 200);
  v_start timestamptz; v_end timestamptz;
begin
  if char_length(coalesce(p_text, '')) > 60 then
    raise exception 'Search text is too long' using errcode = 'P0001', hint = 'SEARCH_INVALID';
  end if;
  if p_from is not null and p_to is not null and p_from > p_to then
    raise exception 'The start date must be before the end date' using errcode = 'P0001', hint = 'SEARCH_INVALID';
  end if;
  if p_status is not null and p_status not in ('pending','confirmed','processing','completed','cancelled') then
    raise exception 'Unknown order status.' using errcode = 'P0001';
  end if;
  if p_payment_status is not null and p_payment_status not in ('pending','successful','failed','cancelled','refunded') then
    raise exception 'Unknown payment status.' using errcode = 'P0001';
  end if;
  v_tokens := array(select t from unnest(regexp_split_to_array(lower(btrim(coalesce(p_text, ''))), '\s+')) t where t <> '');
  if p_from is not null then v_start := p_from::timestamp at time zone 'Asia/Dhaka'; end if;
  if p_to is not null then v_end := (p_to + 1)::timestamp at time zone 'Asia/Dhaka'; end if;

  return coalesce((
    select jsonb_agg(public.order_json(x) order by x.order_date desc)
    from (
      select o.* from public.orders o
      join public.payments pm on pm.order_id = o.id
      where not o.awaiting_payment
        and (v_admin or o.user_id = v_uid)
        and (p_status is null or o.status = p_status)
        and (p_payment_status is null or pm.status = p_payment_status)
        and (v_start is null or o.order_date >= v_start)
        and (v_end is null or o.order_date < v_end)
        and not exists (
          select 1 from unnest(v_tokens) tok
          where (' ' || lower(o.id::text) || ' ' || lower(o.reference) || ' ' || o.contact_phone || ' '
                 || regexp_replace(o.contact_phone, '\D', '', 'g') || ' ' || lower(public.status_label(o.status)) || ' '
                 || lower(public.payment_status_label(pm.status)) || ' '
                 || lower(case pm.method when 'cod' then 'Cash on Delivery' else 'Online Payment' end) || ' '
                 || lower(case when pm.method = 'cod' then (case when pm.status = 'successful' then 'Paid on delivery' else 'Pay on delivery' end)
                               else public.payment_status_label(pm.status) end) || ' '
                 || case when v_admin then lower(o.customer_name) else '' end || ' '
                 || coalesce((select string_agg(lower(i.product_name || ' ' || i.product_code), ' ')
                                from public.order_items i where i.order_id = o.id), ''))
                not like '%' || public.escape_like(tok) || '%' escape '\')
      order by o.order_date desc
      limit v_limit offset greatest(coalesce(p_offset, 0), 0)
    ) x), '[]'::jsonb);
end $$;



-- set_measurements (from 20261020000004)
create or replace function public.set_measurements(p_customer uuid, p_values jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_uid uuid := public.require_user(); v_clean jsonb; p public.profiles%rowtype;
begin
  if p_customer <> v_uid and not public.has_permission('customers.update') then
    raise exception 'You can only change your own measurements.' using errcode = '42501', hint = 'FORBIDDEN';
  end if;
  select * into p from public.profiles where id = p_customer and role = 'customer';
  if not found then
    raise exception 'Customer not found.' using errcode = 'P0001', hint = 'ACCOUNT_NOT_FOUND';
  end if;
  v_clean := public.validate_measurements(p_values);
  insert into public.customer_measurements(user_id, "values", updated_at) values (p_customer, v_clean, now())
  on conflict (user_id) do update set "values" = excluded."values", updated_at = now();
  return public.user_json(p);
end $$;



-- update_order_status (from 20261108000007)
create or replace function public.update_order_status(p_order_id uuid, p_status text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare o public.orders%rowtype;
begin
  perform public.require_permission('orders.update');
  if p_status = 'cancelled' then
    raise exception 'Use the cancel action to cancel an order.' using errcode = 'P0001';
  end if;
  select * into o from public.orders where id = p_order_id for update;
  if not found or o.awaiting_payment then
    raise exception 'Order not found.' using errcode = 'P0001', hint = 'ORDER_NOT_FOUND';
  end if;
  if not ((o.status = 'pending' and p_status = 'confirmed') or (o.status = 'confirmed' and p_status = 'processing')
          or (o.status = 'processing' and p_status = 'completed')) then
    raise exception 'An order cannot move from % to %.', public.status_label(o.status), public.status_label(coalesce(p_status, '?'))
      using errcode = 'P0001', hint = 'ORDER_INVALID_TRANSITION';
  end if;
  update public.orders set status = p_status where id = o.id returning * into o;
  -- Every completed order is a paid order: cash on delivery is collected at the
  -- door ("Paid on delivery"), an online order shows "Paid".
  if p_status = 'completed' then
    update public.payments set status = 'successful'
     where order_id = o.id and status in ('pending', 'failed', 'cancelled');
  end if;
  perform public.notify(o.user_id, 'Order ' || public.status_label(p_status),
    case when p_status = 'completed'
         then 'Your order ' || o.reference || ' is Completed. Share your feedback from the order page.'
         else 'Your order ' || o.reference || ' is now ' || public.status_label(p_status) || '.' end);
  return public.order_json(o);
end $$;



-- admin_save_product (from 20261020000004)
create or replace function public.admin_save_product(p jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_id uuid := nullif(p ->> 'id', '')::uuid;
  v_code text := upper(btrim(coalesce(p ->> 'code', '')));
  v_name text := btrim(coalesce(p ->> 'productName', ''));
  v_desc text := btrim(coalesce(p ->> 'description', ''));
  v_price bigint := nullif(p ->> 'priceMinor', '')::bigint;
  v_cat text := p ->> 'category';
  v_unit text; v_d jsonb := p -> 'discount'; v_d_on boolean := false; v_d_kind text; v_d_val integer;
  v_urls jsonb := coalesce(p -> 'imagePaths', '[]'::jsonb); v_pids jsonb := coalesce(p -> 'imagePublicIds', '[]'::jsonb);
  v_colors jsonb := coalesce(p -> 'colors', '[]'::jsonb); v_sizes jsonb := coalesce(p -> 'sizes', '[]'::jsonb);
  i integer; v_row public.products%rowtype; v_old_pop integer; r record;
begin
  perform public.require_permission(case when v_id is null or not exists (select 1 from public.products x where x.id = v_id) then 'products.create' else 'products.update' end);
  if v_code = '' then raise exception 'Product code is required' using errcode = 'P0001', hint = 'PRODUCT_INVALID'; end if;
  if char_length(v_code) not between 3 and 24 then raise exception 'Use 3-24 characters' using errcode = 'P0001', hint = 'PRODUCT_INVALID'; end if;
  if v_code !~ '^[A-Z0-9]+(-[A-Z0-9]+)*$' then raise exception 'Use letters, digits and single hyphens only' using errcode = 'P0001', hint = 'PRODUCT_INVALID'; end if;
  if v_name = '' then raise exception 'Product name is required' using errcode = 'P0001', hint = 'PRODUCT_INVALID'; end if;
  if v_desc = '' then raise exception 'Description is required' using errcode = 'P0001', hint = 'PRODUCT_INVALID'; end if;
  if v_price is null or v_price <= 0 then raise exception 'Price must be greater than 0' using errcode = 'P0001', hint = 'PRODUCT_INVALID'; end if;
  if v_price > 1000000000 then raise exception 'Price is too large' using errcode = 'P0001', hint = 'PRODUCT_INVALID'; end if;
  if v_cat is null or v_cat not in ('Fabrics','Readymade','Tailoring','Accessories') then
    raise exception 'Unknown category.' using errcode = 'P0001', hint = 'PRODUCT_INVALID';
  end if;
  v_unit := coalesce(nullif(p ->> 'unit', ''), case v_cat when 'Fabrics' then 'yard' when 'Tailoring' then 'service' else 'piece' end);
  if v_unit not in ('yard', 'piece', 'service') then raise exception 'Unknown unit.' using errcode = 'P0001', hint = 'PRODUCT_INVALID'; end if;

  if v_d is not null and jsonb_typeof(v_d) = 'object' then
    v_d_on := coalesce((v_d ->> 'enabled')::boolean, false);
    v_d_kind := v_d ->> 'kind';
    v_d_val := nullif(v_d ->> 'value', '')::integer;
    if v_d_on then
      if v_d_val is null or v_d_val <= 0 then raise exception 'Enter a value greater than 0' using errcode = 'P0001', hint = 'DISCOUNT_INVALID'; end if;
      if v_d_kind = 'percent' then
        if v_d_val > 99 then raise exception 'Percentage must be between 1 and 99' using errcode = 'P0001', hint = 'DISCOUNT_INVALID'; end if;
      elsif v_d_kind = 'fixed' then
        if v_d_val >= v_price then raise exception 'A fixed discount must be less than the price' using errcode = 'P0001', hint = 'DISCOUNT_INVALID'; end if;
      else
        raise exception 'Choose a percentage or a fixed amount.' using errcode = 'P0001', hint = 'DISCOUNT_INVALID';
      end if;
    elsif v_d_kind is null or v_d_val is null or v_d_val <= 0 or v_d_kind not in ('percent', 'fixed')
          or (v_d_kind = 'percent' and v_d_val > 99) then
      v_d_kind := null; v_d_val := null;    -- keep only sane saved-but-disabled settings
    end if;
  end if;

  if jsonb_typeof(v_urls) <> 'array' or jsonb_typeof(v_pids) <> 'array' or jsonb_array_length(v_urls) <> jsonb_array_length(v_pids) then
    raise exception 'Invalid images.' using errcode = 'P0001', hint = 'IMAGE_INVALID';
  end if;
  if jsonb_array_length(v_urls) > 4 then raise exception 'You can add up to 4 images.' using errcode = 'P0001', hint = 'IMAGE_INVALID'; end if;
  for i in 0..jsonb_array_length(v_urls) - 1 loop
    if not public.cloudinary_url_ok(v_urls ->> i, v_pids ->> i, 'toptailers/products/') then
      raise exception 'Invalid product image.' using errcode = 'P0001', hint = 'IMAGE_INVALID';
    end if;
    if exists (select 1 from public.product_images pi where pi.public_id = v_pids ->> i and pi.product_id is distinct from v_id) then
      raise exception 'An image is already used by another product.' using errcode = 'P0001', hint = 'IMAGE_INVALID';
    end if;
  end loop;

  begin
    if v_id is null then
      insert into public.products(code, product_name, description, price_minor, category, availability, unit,
          requires_measurements, is_featured, popularity, specs, discount_enabled, discount_kind, discount_value)
      values (v_code, v_name, v_desc, v_price, v_cat, coalesce((p ->> 'availability')::boolean, true), v_unit,
          coalesce((p ->> 'requiresMeasurements')::boolean, false), coalesce((p ->> 'isFeatured')::boolean, false),
          coalesce((p ->> 'popularity')::integer, 0), coalesce(p -> 'specs', '{}'::jsonb), v_d_on, v_d_kind, v_d_val)
      returning * into v_row;
    else
      select popularity into v_old_pop from public.products where id = v_id and deleted_at is null;
      if not found then raise exception 'This product no longer exists.' using errcode = 'P0001', hint = 'PRODUCT_NOT_FOUND'; end if;
      update public.products set code = v_code, product_name = v_name, description = v_desc, price_minor = v_price,
          category = v_cat, availability = coalesce((p ->> 'availability')::boolean, availability), unit = v_unit,
          requires_measurements = coalesce((p ->> 'requiresMeasurements')::boolean, requires_measurements),
          is_featured = coalesce((p ->> 'isFeatured')::boolean, is_featured),
          popularity = coalesce((p ->> 'popularity')::integer, v_old_pop),
          specs = coalesce(p -> 'specs', specs), discount_enabled = v_d_on, discount_kind = v_d_kind, discount_value = v_d_val
       where id = v_id returning * into v_row;
    end if;
  exception when unique_violation then
    raise exception 'Product code % is already used by another product.', v_code using errcode = 'P0001', hint = 'PRODUCT_CODE_TAKEN';
  end;

  -- images: replaced images are queued for Cloudinary cleanup by a trigger
  delete from public.product_images where product_id = v_row.id and public_id <> all (array(select jsonb_array_elements_text(v_pids)));
  update public.product_images set position = position + 10 where product_id = v_row.id;
  for i in 0..jsonb_array_length(v_urls) - 1 loop
    insert into public.product_images(product_id, url, public_id, position) values (v_row.id, v_urls ->> i, v_pids ->> i, i)
    on conflict (public_id) do update set position = excluded.position, url = excluded.url;
  end loop;

  delete from public.product_variants where product_id = v_row.id;
  i := 0;
  for r in select btrim(c ->> 'name') as name, (c ->> 'argb')::bigint as argb from jsonb_array_elements(v_colors) c loop
    if r.name is null or r.name = '' then continue; end if;
    insert into public.product_variants(product_id, type, name, argb, position) values (v_row.id, 'color', r.name, coalesce(r.argb, 10395294), i)
    on conflict do nothing;
    i := i + 1;
  end loop;
  i := 0;
  for r in select btrim(s) as name from jsonb_array_elements_text(v_sizes) s loop
    if r.name = '' then continue; end if;
    insert into public.product_variants(product_id, type, name, position) values (v_row.id, 'size', r.name, i) on conflict do nothing;
    i := i + 1;
  end loop;

  select * into v_row from public.products where id = v_row.id;
  return public.product_json(v_row);
end $$;


-- ===== grants =====
revoke all on function public.admin_list_account_actions(uuid, integer), public.admin_set_customer_suspended(uuid, boolean, text),
  public.admin_delete_manager(uuid, text) from public, anon;
grant execute on function public.admin_list_account_actions(uuid, integer), public.admin_set_customer_suspended(uuid, boolean, text),
  public.admin_delete_manager(uuid, text) to authenticated;
revoke all on function public.admin_get_deleted_manager(uuid), public.admin_mark_manager_restored(uuid, uuid, uuid, text) from public, anon, authenticated;
grant execute on function public.admin_get_deleted_manager(uuid), public.admin_mark_manager_restored(uuid, uuid, uuid, text) to service_role;
