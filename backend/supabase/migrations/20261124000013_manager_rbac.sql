-- Shop managers: role-based access control, blocking and the deleted-managers archive.
--
--   * Admin creates manager accounts (Edge Function `admin-managers` creates the sign-in,
--     then calls admin_promote_manager) and owns every manager operation.
--   * A manager's powers come ONLY from the permissions of the role the admin assigns.
--   * Customers and managers are isolated: customer lists never contain managers and the
--     manager list never contains customers.
set check_function_bodies = off;

-- ===== account state =====
alter table public.profiles add column blocked_at timestamptz;
alter table public.profiles add column blocked_reason text;

-- ===== permission catalogue + manager roles =====
create table public.permissions (
  key text primary key,
  label text not null,
  description text not null default ''
);
insert into public.permissions(key, label, description) values
  ('complaints.view',     'View complaints',          'See every complaint and its customer-visible conversation.'),
  ('complaints.act',      'Act on complaints',        'Reply to customers, upload attachments, solve, close or escalate complaints at manager level.'),
  ('complaints.internal', 'Internal complaint notes', 'Read and write internal comments (never visible to customers).'),
  ('chat.support',        'Customer support chat',    'See waiting chats and reply to customers in live support chat.');

create table public.manager_roles (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(btrim(name)) between 2 and 60),
  description text not null default '',
  permissions text[] not null default '{}',
  is_system boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index manager_roles_name_key on public.manager_roles (lower(btrim(name)));

insert into public.manager_roles(name, description, permissions, is_system) values
  ('Senior Manager',    'Full manager access: complaints, internal notes and support chat.',
     array['complaints.view','complaints.act','complaints.internal','chat.support'], true),
  ('Complaint Handler', 'Handles customer complaints, including internal notes.',
     array['complaints.view','complaints.act','complaints.internal'], true),
  ('Chat Support',      'Answers live support chats and can read complaints.',
     array['chat.support','complaints.view'], true);

create table public.manager_accounts (
  user_id uuid primary key references public.profiles (id) on delete restrict,
  role_id uuid not null references public.manager_roles (id) on delete restrict,
  created_by uuid references public.profiles (id),
  updated_at timestamptz not null default now()
);

create table public.deleted_managers (
  id uuid primary key default gen_random_uuid(),
  original_user_id uuid not null unique,
  name text not null,
  email text not null,
  phone text not null default '',
  role_name text,
  permissions text[] not null default '{}',
  was_blocked boolean not null default false,
  account_created_at timestamptz not null,
  deleted_at timestamptz not null default now(),
  deleted_by uuid
);
create index deleted_managers_deleted_idx on public.deleted_managers (deleted_at desc);

alter table public.permissions enable row level security;
alter table public.manager_roles enable row level security;
alter table public.manager_accounts enable row level security;
alter table public.deleted_managers enable row level security;   -- no policies: read through the admin_* RPCs
revoke all on public.permissions, public.manager_roles, public.manager_accounts, public.deleted_managers
  from public, anon, authenticated;
grant all on public.permissions, public.manager_roles, public.manager_accounts, public.deleted_managers to service_role;

create function public.manager_roles_guard() returns trigger language plpgsql as $$
begin
  if exists (select 1 from unnest(new.permissions) k where k not in (select key from public.permissions)) then
    raise exception 'Unknown permission.' using errcode = 'P0001', hint = 'PERMISSION_INVALID';
  end if;
  new.permissions := (select coalesce(array_agg(distinct k order by k), '{}') from unnest(new.permissions) k);
  new.updated_at := now();
  return new;
end $$;
create trigger manager_roles_guard before insert or update on public.manager_roles
  for each row execute function public.manager_roles_guard();

-- ===== authorization helpers =====
create function public.is_active_manager() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles p
                  where p.id = auth.uid() and p.role = 'manager' and p.deleted_at is null and p.blocked_at is null)
$$;

-- Admin holds every permission; a manager holds exactly the permissions of the assigned role.
create function public.has_permission(p_key text) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_admin() or exists (
    select 1 from public.profiles p
      join public.manager_accounts ma on ma.user_id = p.id
      join public.manager_roles r on r.id = ma.role_id
     where p.id = auth.uid() and p.role = 'manager' and p.deleted_at is null and p.blocked_at is null
       and p_key = any (r.permissions))
$$;

create function public.require_permission(p_key text) returns uuid
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.require_user();
  if not public.has_permission(p_key) then
    raise exception 'You do not have permission to do this.' using errcode = '42501', hint = 'FORBIDDEN';
  end if;
  return auth.uid();
end $$;

-- Customers and signed-out sessions can never act as staff.
create function public.require_staff() returns uuid
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.require_user();
  if not (public.is_admin() or public.is_active_manager()) then
    raise exception 'You do not have permission to do this.' using errcode = '42501', hint = 'FORBIDDEN';
  end if;
  return auth.uid();
end $$;

-- A blocked account's still-valid token stops working immediately.
create or replace function public.require_user() returns uuid language plpgsql stable as $$
begin
  if auth.uid() is null then
    raise exception 'Please sign in.' using errcode = '28000', hint = 'UNAUTHENTICATED';
  end if;
  if exists (select 1 from public.profiles p where p.id = auth.uid() and p.deleted_at is not null) then
    raise exception 'This account has been deleted.' using errcode = '28000', hint = 'UNAUTHENTICATED';
  end if;
  if exists (select 1 from public.profiles p where p.id = auth.uid() and p.blocked_at is not null) then
    raise exception 'This account has been blocked. Please contact the shop admin.' using errcode = '28000', hint = 'ACCOUNT_BLOCKED';
  end if;
  return auth.uid();
end $$;

-- ===== profile JSON: add permissions for managers (additive; existing keys unchanged) =====
create or replace function public.user_json(p public.profiles) returns jsonb
language sql stable set search_path = public as $$
  select jsonb_build_object('id', p.id, 'name', p.name, 'email', p.email, 'phone', p.phone, 'address', p.address,
    'profileImage', p.profile_image_url, 'profileImagePublicId', p.profile_image_public_id,
    'role', p.role, 'createdAt', p.created_at,
    'measurements', coalesce((select m."values" from public.customer_measurements m where m.user_id = p.id), '{}'::jsonb))
  || case when p.role = 'manager' then jsonb_build_object(
       'permissions', coalesce((select to_jsonb(r.permissions) from public.manager_accounts ma
                                  join public.manager_roles r on r.id = ma.role_id where ma.user_id = p.id), '[]'::jsonb),
       'managerRole', (select r.name from public.manager_accounts ma
                         join public.manager_roles r on r.id = ma.role_id where ma.user_id = p.id))
     else '{}'::jsonb end
$$;

-- ===== admin: permission catalogue and roles =====
create function public.admin_list_permissions() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.require_admin();
  return coalesce((select jsonb_agg(jsonb_build_object('key', key, 'label', label, 'description', description) order by key)
                     from public.permissions), '[]'::jsonb);
end $$;

create function public.manager_role_json(r public.manager_roles) returns jsonb
language sql stable set search_path = public as $$
  select jsonb_build_object('id', r.id, 'name', r.name, 'description', r.description,
    'permissions', to_jsonb(r.permissions), 'isSystem', r.is_system,
    'managerCount', (select count(*) from public.manager_accounts ma join public.profiles p on p.id = ma.user_id
                      where ma.role_id = r.id and p.deleted_at is null))
$$;

create function public.admin_list_manager_roles() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.require_admin();
  return coalesce((select jsonb_agg(public.manager_role_json(r) order by r.is_system desc, r.name) from public.manager_roles r), '[]'::jsonb);
end $$;

create function public.admin_save_manager_role(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_id uuid := nullif(p ->> 'id', '')::uuid;
  v_name text := btrim(coalesce(p ->> 'name', ''));
  v_perms text[] := coalesce((select array_agg(x) from jsonb_array_elements_text(coalesce(p -> 'permissions', '[]'::jsonb)) x), '{}');
  r public.manager_roles%rowtype;
begin
  perform public.require_admin();
  if char_length(v_name) < 2 then
    raise exception 'Enter a role name (at least 2 characters).' using errcode = 'P0001', hint = 'ROLE_INVALID';
  end if;
  begin
    if v_id is null then
      insert into public.manager_roles(name, description, permissions)
      values (v_name, left(btrim(coalesce(p ->> 'description', '')), 300), v_perms) returning * into r;
    else
      update public.manager_roles set name = v_name, description = left(btrim(coalesce(p ->> 'description', '')), 300),
             permissions = v_perms where id = v_id returning * into r;
      if not found then
        raise exception 'Role not found.' using errcode = 'P0001', hint = 'ROLE_NOT_FOUND';
      end if;
    end if;
  exception when unique_violation then
    raise exception 'A role named "%" already exists.', v_name using errcode = 'P0001', hint = 'ROLE_NAME_TAKEN';
  end;
  return public.manager_role_json(r);
end $$;

create function public.admin_delete_manager_role(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare r public.manager_roles%rowtype;
begin
  perform public.require_admin();
  select * into r from public.manager_roles where id = p_id for update;
  if not found then
    raise exception 'Role not found.' using errcode = 'P0001', hint = 'ROLE_NOT_FOUND';
  end if;
  if r.is_system then
    raise exception 'Built-in roles cannot be deleted.' using errcode = 'P0001', hint = 'ROLE_PROTECTED';
  end if;
  if exists (select 1 from public.manager_accounts ma where ma.role_id = p_id) then
    raise exception 'Reassign the managers using this role first.' using errcode = 'P0001', hint = 'ROLE_IN_USE';
  end if;
  delete from public.manager_roles where id = p_id;
end $$;

-- ===== admin: managers =====
create function public.manager_json(p public.profiles) returns jsonb
language sql stable set search_path = public as $$
  select jsonb_build_object('id', p.id, 'name', p.name, 'email', p.email, 'phone', p.phone,
    'profileImage', p.profile_image_url, 'createdAt', p.created_at,
    'blocked', p.blocked_at is not null, 'blockedAt', p.blocked_at, 'blockedReason', p.blocked_reason,
    'roleId', ma.role_id, 'roleName', r.name, 'permissions', coalesce(to_jsonb(r.permissions), '[]'::jsonb))
  from (select 1) s
  left join public.manager_accounts ma on ma.user_id = p.id
  left join public.manager_roles r on r.id = ma.role_id
$$;

create function public.admin_list_managers() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.require_admin();
  return coalesce((select jsonb_agg(public.manager_json(p) order by p.created_at desc)
                     from public.profiles p where p.role = 'manager' and p.deleted_at is null), '[]'::jsonb);
end $$;

-- Called by the Edge Function (service role) right after it created the sign-in.
create function public.admin_promote_manager(p_user uuid, p_role uuid, p_created_by uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.profiles%rowtype;
begin
  if not exists (select 1 from public.manager_roles where id = p_role) then
    raise exception 'Role not found.' using errcode = 'P0001', hint = 'ROLE_NOT_FOUND';
  end if;
  select * into p from public.profiles where id = p_user for update;
  if not found or p.role <> 'customer' or p.deleted_at is not null then
    raise exception 'That account cannot become a manager.' using errcode = 'P0001', hint = 'MANAGER_INVALID';
  end if;
  update public.profiles set role = 'manager' where id = p_user returning * into p;
  insert into public.manager_accounts(user_id, role_id, created_by) values (p_user, p_role, p_created_by);
  delete from public.notifications where user_id = p_user;       -- drop the customer welcome message
  perform public.notify(p_user, 'Welcome to the team', 'Your shop manager account is ready.');
  return public.manager_json(p);
end $$;

create function public.admin_set_manager_role(p_manager uuid, p_role uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.profiles%rowtype;
begin
  perform public.require_admin();
  select * into p from public.profiles where id = p_manager and role = 'manager' and deleted_at is null for update;
  if not found then
    raise exception 'Manager not found.' using errcode = 'P0001', hint = 'MANAGER_NOT_FOUND';
  end if;
  if not exists (select 1 from public.manager_roles where id = p_role) then
    raise exception 'Role not found.' using errcode = 'P0001', hint = 'ROLE_NOT_FOUND';
  end if;
  update public.manager_accounts set role_id = p_role, updated_at = now() where user_id = p_manager;
  return public.manager_json(p);
end $$;

create function public.admin_update_manager(p_manager uuid, p_name text, p_phone text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.profiles%rowtype; v_phone text := public.normalize_phone(p_phone);
begin
  perform public.require_admin();
  if char_length(btrim(coalesce(p_name, ''))) < 2 then
    raise exception 'Name must be at least 2 characters.' using errcode = 'P0001';
  end if;
  if btrim(coalesce(p_phone, '')) <> '' and v_phone is null then
    raise exception 'Enter a valid mobile number (e.g. 01712345678).' using errcode = 'P0001';
  end if;
  update public.profiles set name = btrim(p_name), phone = coalesce(v_phone, '')
   where id = p_manager and role = 'manager' and deleted_at is null returning * into p;
  if not found then
    raise exception 'Manager not found.' using errcode = 'P0001', hint = 'MANAGER_NOT_FOUND';
  end if;
  return public.manager_json(p);
end $$;

create function public.admin_set_manager_blocked(p_manager uuid, p_blocked boolean, p_reason text default '') returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.profiles%rowtype;
begin
  perform public.require_admin();
  update public.profiles
     set blocked_at = case when p_blocked then coalesce(blocked_at, now()) else null end,
         blocked_reason = case when p_blocked then nullif(left(btrim(coalesce(p_reason, '')), 300), '') else null end
   where id = p_manager and role = 'manager' and deleted_at is null returning * into p;
  if not found then
    raise exception 'Manager not found.' using errcode = 'P0001', hint = 'MANAGER_NOT_FOUND';
  end if;
  return public.manager_json(p);
end $$;

-- Archives the manager, retires the profile (complaint history keeps pointing at it) and removes the sign-in.
create function public.admin_delete_manager(p_manager uuid) returns void
language plpgsql security definer set search_path = public as $$
declare
  v_admin uuid := public.require_admin();
  p public.profiles%rowtype; v_role text; v_perms text[];
begin
  select * into p from public.profiles where id = p_manager and role = 'manager' and deleted_at is null for update;
  if not found then
    raise exception 'Manager not found.' using errcode = 'P0001', hint = 'MANAGER_NOT_FOUND';
  end if;
  select r.name, r.permissions into v_role, v_perms from public.manager_accounts ma
    join public.manager_roles r on r.id = ma.role_id where ma.user_id = p_manager;
  insert into public.deleted_managers(original_user_id, name, email, phone, role_name, permissions, was_blocked,
      account_created_at, deleted_by)
  values (p_manager, p.name, p.email, p.phone, v_role, coalesce(v_perms, '{}'), p.blocked_at is not null, p.created_at, v_admin);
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

create function public.admin_list_deleted_managers() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.require_admin();
  return coalesce((select jsonb_agg(jsonb_build_object(
      'id', d.id, 'originalUserId', d.original_user_id, 'name', d.name, 'email', d.email, 'phone', d.phone,
      'roleName', d.role_name, 'permissions', to_jsonb(d.permissions), 'wasBlocked', d.was_blocked,
      'accountCreatedAt', d.account_created_at, 'deletedAt', d.deleted_at) order by d.deleted_at desc)
    from public.deleted_managers d), '[]'::jsonb);
end $$;

-- ===== privileges =====
revoke execute on function public.is_active_manager(), public.has_permission(text), public.require_permission(text),
  public.require_staff(), public.manager_role_json(public.manager_roles), public.manager_json(public.profiles),
  public.admin_list_permissions(), public.admin_list_manager_roles(), public.admin_save_manager_role(jsonb),
  public.admin_delete_manager_role(uuid), public.admin_list_managers(), public.admin_promote_manager(uuid, uuid, uuid),
  public.admin_set_manager_role(uuid, uuid), public.admin_update_manager(uuid, text, text),
  public.admin_set_manager_blocked(uuid, boolean, text), public.admin_delete_manager(uuid),
  public.admin_list_deleted_managers() from public, anon;
grant execute on function public.is_active_manager(), public.has_permission(text), public.require_permission(text),
  public.require_staff(), public.admin_list_permissions(), public.admin_list_manager_roles(),
  public.admin_save_manager_role(jsonb), public.admin_delete_manager_role(uuid), public.admin_list_managers(),
  public.admin_set_manager_role(uuid, uuid), public.admin_update_manager(uuid, text, text),
  public.admin_set_manager_blocked(uuid, boolean, text), public.admin_delete_manager(uuid),
  public.admin_list_deleted_managers() to authenticated;
-- admin_promote_manager is service-role only (the Edge Function creates the sign-in first).
grant execute on function public.admin_promote_manager(uuid, uuid, uuid), public.manager_role_json(public.manager_roles),
  public.manager_json(public.profiles) to service_role;
