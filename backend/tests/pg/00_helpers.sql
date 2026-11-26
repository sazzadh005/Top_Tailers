-- Test helpers for the SQL regression suite (run by tests/pg/run.sh against a real PostgreSQL).
-- Impersonation mirrors Supabase: role `authenticated` + request.jwt.claim.sub drives auth.uid().
create schema if not exists t;

create or replace function t.as_user(p_uid uuid) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', p_uid::text, true);
  execute 'set local role authenticated';
end $$;
create or replace function t.as_anon() returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', '', true);
  execute 'set local role anon';
end $$;
create or replace function t.as_service() returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', '', true);
  execute 'set local role service_role';
end $$;
create or replace function t.reset() returns void language plpgsql as $$
begin
  execute 'reset role';
  perform set_config('request.jwt.claim.sub', '', true);
end $$;

-- Runs sql and requires it to FAIL with a message containing frag (as the current role).
create or replace function t.fails(p_sql text, p_frag text) returns void language plpgsql as $$
begin
  begin
    execute p_sql;
  exception when others then
    if position(lower(p_frag) in lower(sqlerrm)) = 0 then
      raise exception 'TEST FAILED: expected error containing "%", got "%" for: %', p_frag, sqlerrm, p_sql;
    end if;
    return;
  end;
  raise exception 'TEST FAILED: expected error containing "%", but it succeeded: %', p_frag, p_sql;
end $$;

create or replace function t.eq(p_what text, p_actual anyelement, p_expected anyelement) returns void language plpgsql as $$
begin
  if p_actual is distinct from p_expected then
    raise exception 'TEST FAILED: % -> expected %, got %', p_what, p_expected, p_actual;
  end if;
end $$;
create or replace function t.ok(p_what text, p_cond boolean) returns void language plpgsql as $$
begin
  if p_cond is not true then raise exception 'TEST FAILED: %', p_what; end if;
end $$;

create or replace function t.signup(p_email text, p_meta jsonb default '{}'::jsonb) returns uuid language plpgsql as $$
declare v uuid;
begin
  insert into auth.users(email, raw_user_meta_data) values (p_email, p_meta) returning id into v;
  return v;
end $$;

-- Fixture people used by the suites (idempotent per database).
create table if not exists t.people (name text primary key, id uuid not null);
create or replace function t.person(p_name text) returns uuid language sql stable as $$
  select id from t.people where name = p_name $$;
create or replace function t.seed_people() returns void language plpgsql as $$
declare v uuid;
begin
  if exists (select 1 from t.people) then return; end if;
  v := t.signup('admin@toptailers.test', '{"name":"Shop Admin","phone":"01800000000","address":"Main Road, Gazipur"}');
  perform public.provision_admin('admin@toptailers.test');
  insert into t.people values ('admin', v);
  insert into t.people values ('rahim', t.signup('rahim@example.com', '{"name":"Rahim Uddin","phone":"01712345678","address":"House 12, Road 4, Gazipur Sadar"}'));
  insert into t.people values ('nusrat', t.signup('nusrat@example.com', '{"name":"Nusrat Jahan","phone":"01911223344","address":"House 7, Road 2, Gazipur Sadar"}'));
  insert into t.people values ('mgr1', t.signup('mgr1@toptailers.test', '{"name":"Manager One","phone":"01711111111"}'));
  insert into t.people values ('mgr2', t.signup('mgr2@toptailers.test', '{"name":"Manager Two","phone":"01722222222"}'));
  insert into t.people values ('mgr3', t.signup('mgr3@toptailers.test', '{"name":"Manager Three","phone":"01733333333"}'));
end $$;

-- mgr1 = Senior Manager, mgr2 = Chat Support (view only), mgr3 = Complaint Handler.
create or replace function t.seed_managers() returns void language plpgsql as $$
begin
  perform t.reset();
  perform public.admin_promote_manager(t.person('mgr1'), (select id from public.manager_roles where name = 'Senior Manager'), t.person('admin'));
  perform public.admin_promote_manager(t.person('mgr2'), (select id from public.manager_roles where name = 'Chat Support'), t.person('admin'));
  perform public.admin_promote_manager(t.person('mgr3'), (select id from public.manager_roles where name = 'Complaint Handler'), t.person('admin'));
end $$;

-- A Cloudinary upload the server "issued" to p_uid (what cloudinary-sign records), as an attachment JSON object.
create or replace function t.upload(p_uid uuid, p_name text) returns jsonb language plpgsql as $$
declare v_pid text := 'toptailers/complaints/' || p_name;
begin
  insert into public.image_upload_tickets(public_id, issued_to) values (v_pid, p_uid) on conflict (public_id) do nothing;
  return jsonb_build_object('url', 'https://res.cloudinary.com/hmpqmney/image/upload/v1/' || v_pid || '.jpg', 'publicId', v_pid);
end $$;

create or replace function t.complaint_input(p_extra jsonb default '{}'::jsonb) returns jsonb language sql stable security definer as $$
  select jsonb_build_object(
    'categoryId', (select id from public.complaint_categories where name = 'Order & Delivery'),
    'subcategoryId', (select s.id from public.complaint_subcategories s join public.complaint_categories c on c.id = s.category_id
                       where c.name = 'Order & Delivery' and s.name = 'Late delivery'),
    'subject', 'Order arrived late', 'description', 'The order reached me three days after the promised date.',
    'incidentAt', now() - interval '2 hours') || p_extra
$$;

grant usage on schema t to public;
grant execute on all functions in schema t to public;
grant select on t.people to public;
