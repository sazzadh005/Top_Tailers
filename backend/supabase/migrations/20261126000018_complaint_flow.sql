-- Migration 18: complaint flow.
--   * creator and customer are recorded separately (staff can raise a complaint on a customer's behalf)
--   * description limit 700 characters for new complaints (older rows keep their text)
--   * assigned officer = first staff member who acts; closed_at recorded by a trigger
--   * customers see a closed complaint for 15 calendar days after closure (shop time zone); the record is kept
--   * internal attachments can only come from staff (DB trigger), on top of the existing comment check + RLS

insert into public.permissions(key, label, description) values
  ('complaints.create', 'Create complaints for customers', 'Raise a complaint on behalf of a customer (e.g. one who phoned in) and look customers up for it.')
on conflict (key) do nothing;
update public.manager_roles set permissions = (select array_agg(key order by key) from public.permissions)
 where name = 'Senior Manager' and is_system;
update public.manager_roles set permissions = permissions || array['complaints.create']
 where name in ('Customer Service Agent', 'Complaint Handler') and is_system and not ('complaints.create' = any (permissions));

alter table public.complaints
  add column if not exists created_by uuid references public.profiles (id),
  add column if not exists created_by_role text not null default 'customer' check (created_by_role in ('customer', 'manager', 'admin')),
  add column if not exists assigned_officer uuid references public.profiles (id),
  add column if not exists closed_at timestamptz;
update public.complaints set created_by = customer_id where created_by is null;
update public.complaints set closed_at = coalesce(resolved_at, updated_at) where status = 'closed' and closed_at is null;
create index if not exists complaints_closed_idx on public.complaints (customer_id, closed_at) where status = 'closed';

create function public.complaints_closed_at() returns trigger language plpgsql as $$
begin
  if new.status = 'closed' and old.status <> 'closed' then new.closed_at := now();
  elsif new.status <> 'closed' then new.closed_at := null; end if;
  return new;
end $$;
create trigger complaints_closed_at before update on public.complaints for each row execute function public.complaints_closed_at();

-- first staff actor becomes the assigned officer (events are written by every staff action)
create function public.complaint_event_officer() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.actor_role in ('manager', 'admin') and new.actor_id is not null then
    update public.complaints set assigned_officer = new.actor_id where id = new.complaint_id and assigned_officer is null;
  end if;
  return new;
end $$;
create trigger complaint_event_officer after insert on public.complaint_events for each row execute function public.complaint_event_officer();
-- a staff comment without an event (plain reply) also counts
create function public.complaint_comment_officer() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.author_role in ('manager', 'admin') and new.author_id is not null then
    update public.complaints set assigned_officer = new.author_id where id = new.complaint_id and assigned_officer is null;
  end if;
  return new;
end $$;
create trigger complaint_comment_officer after insert on public.complaint_comments for each row execute function public.complaint_comment_officer();

create function public.complaint_attachment_guard() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.visibility = 'internal' and not exists (
       select 1 from public.profiles p where p.id = new.uploaded_by and p.role in ('manager', 'admin')) then
    raise exception 'Only staff can add internal attachments.' using errcode = '42501', hint = 'FORBIDDEN';
  end if;
  return new;
end $$;
create trigger complaint_attachment_guard before insert on public.complaint_attachments for each row execute function public.complaint_attachment_guard();

-- customers: closed complaints disappear 15 days after closure (records are kept for staff)
create function public.complaint_customer_visible(c public.complaints) returns boolean
language sql stable set search_path = public as $$
  select c.status <> 'closed' or c.closed_at is null
      or (now() at time zone (select timezone from public.sla_settings))::date
         <= (c.closed_at at time zone (select timezone from public.sla_settings))::date + 15
$$;

create or replace function public.complaint_json(c public.complaints, p_staff boolean) returns jsonb
language sql stable set search_path = public as $$
  select jsonb_build_object(
    'id', c.id, 'ticketNo', c.ticket_no, 'subject', c.subject, 'description', c.description,
    'category', (select name from public.complaint_categories where id = c.category_id),
    'subcategory', (select name from public.complaint_subcategories where id = c.subcategory_id),
    'categoryId', c.category_id, 'subcategoryId', c.subcategory_id,
    'incidentAt', c.incident_at, 'status', c.status, 'createdAt', c.created_at, 'updatedAt', c.updated_at,
    'closedAt', c.closed_at,
    'assignedOfficerName', (select name from public.profiles where id = c.assigned_officer),
    'orderReference', (select o.reference from public.orders o where o.id = c.order_id),
    'resolution', c.resolution, 'resolvedAt', c.resolved_at)
  || case when p_staff then jsonb_build_object(
      'customerId', c.customer_id,
      'customerName', (select name from public.profiles where id = c.customer_id),
      'customerPhone', (select phone from public.profiles where id = c.customer_id),
      'customerEmail', (select email from public.profiles where id = c.customer_id),
      'createdByName', (select name from public.profiles where id = c.created_by),
      'createdByRole', c.created_by_role,
      'assignedLevel', c.assigned_level, 'slaDueAt', c.sla_due_at, 'escalatedAt', c.escalated_at,
      'escalationReason', c.escalation_reason, 'firstResponseAt', c.first_response_at,
      'lastActorName', (select name from public.profiles where id = c.last_actor_id))
    else '{}'::jsonb end
$$;

create or replace function public.my_complaints() returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform public.require_user();
  perform public.escalate_overdue_complaints();
  return coalesce((select jsonb_agg(public.complaint_json(c, false) order by c.created_at desc)
                     from public.complaints c where c.customer_id = auth.uid() and public.complaint_customer_visible(c)), '[]'::jsonb);
end $$;

-- get_complaint: same body as before + the 15-day rule for the owning customer
do $mig$
declare src text;
begin
  select pg_get_functiondef('public.get_complaint(uuid)'::regprocedure) into src;
  src := replace(src, E'  if c.customer_id = v_uid then v_staff := false; v_internal := false; end if;',
    E'  if c.customer_id = v_uid then\n    v_staff := false; v_internal := false;\n    if not public.complaint_customer_visible(c) then\n      raise exception ''Complaint not found.'' using errcode = ''P0001'', hint = ''COMPLAINT_NOT_FOUND'';\n    end if;\n  end if;');
  if position('complaint_customer_visible' in src) = 0 then raise exception 'get_complaint patch did not apply'; end if;
  execute src;
end $mig$;

-- ===== creation (customer, or staff on behalf of a customer) =====
create function public.complaint_create(p jsonb, v_customer uuid, v_actor uuid, v_actor_role text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_name text; v_cat uuid := nullif(p ->> 'categoryId', '')::uuid; v_sub uuid := nullif(p ->> 'subcategoryId', '')::uuid;
  v_subject text := btrim(coalesce(p ->> 'subject', '')); v_desc text := btrim(coalesce(p ->> 'description', ''));
  v_incident timestamptz; v_order uuid := nullif(p ->> 'orderId', '')::uuid;
  v_ticket text; c public.complaints%rowtype; v_managers integer; v_level text := 'manager'; v_behalf boolean := v_actor <> v_customer;
begin
  if v_cat is null or not exists (select 1 from public.complaint_categories where id = v_cat and active) then
    raise exception 'Please choose a complaint category.' using errcode = 'P0001', hint = 'COMPLAINT_INVALID';
  end if;
  if v_sub is null or not exists (select 1 from public.complaint_subcategories where id = v_sub and category_id = v_cat and active) then
    raise exception 'Please choose a subcategory.' using errcode = 'P0001', hint = 'COMPLAINT_INVALID';
  end if;
  if char_length(v_subject) not between 3 and 120 then
    raise exception 'Enter a short subject (3 to 120 characters).' using errcode = 'P0001', hint = 'COMPLAINT_INVALID';
  end if;
  if char_length(v_desc) not between 10 and 700 then
    raise exception 'Describe the problem in 10 to 700 characters.' using errcode = 'P0001', hint = 'COMPLAINT_INVALID';
  end if;
  begin v_incident := (p ->> 'incidentAt')::timestamptz; exception when others then v_incident := null; end;
  if v_incident is null or v_incident > now() + interval '5 minutes' or v_incident < now() - interval '1 year' then
    raise exception 'Enter when it happened (not in the future, within the last year).' using errcode = 'P0001', hint = 'COMPLAINT_INVALID';
  end if;
  if v_order is not null and not exists (select 1 from public.orders o where o.id = v_order and o.user_id = v_customer and not o.awaiting_payment) then
    raise exception 'That order was not found.' using errcode = 'P0001', hint = 'COMPLAINT_INVALID';
  end if;
  select count(*) into v_managers from public.profiles p2
    join public.manager_accounts ma on ma.user_id = p2.id join public.manager_roles r on r.id = ma.role_id
   where p2.role = 'manager' and p2.deleted_at is null and p2.blocked_at is null and 'complaints.act' = any (r.permissions);
  if v_managers = 0 then v_level := 'admin'; end if;

  v_ticket := public.next_complaint_ticket();
  insert into public.complaints(ticket_no, customer_id, created_by, created_by_role, category_id, subcategory_id, order_id, subject,
                                description, incident_at, assigned_level, sla_due_at, status, escalated_at, escalation_reason)
  values (v_ticket, v_customer, v_actor, v_actor_role, v_cat, v_sub, v_order, v_subject, v_desc, v_incident, v_level,
          case when v_level = 'manager' then public.sla_due_from(now()) end,
          case when v_level = 'manager' then 'open' else 'escalated' end,
          case when v_level = 'admin' then now() end, case when v_level = 'admin' then 'no_manager' end)
  returning * into c;
  perform public.complaint_attach(c.id, null, v_actor, p -> 'attachments', 'external');
  insert into public.complaint_events(complaint_id, kind, to_status, actor_id, actor_role, note)
  values (c.id, 'created', c.status, v_actor, v_actor_role,
          case when v_behalf then 'Complaint raised on your behalf by our team.' else 'Complaint received.' end);

  select name into v_name from public.profiles where id = v_customer;
  if v_level = 'manager' then
    perform public.notify_permission_holders('complaints.view', 'New complaint ' || v_ticket, v_subject || ' (from ' || v_name || ')');
  else
    perform public.notify_admins('New complaint ' || v_ticket, v_subject || ' (from ' || v_name || '). No manager is available.');
  end if;
  perform public.notify(v_customer, case when v_behalf then 'Complaint raised for you' else 'Complaint received' end,
    'Your complaint ' || v_ticket || ' was ' || case when v_behalf then 'raised for you by our team.' else 'received.' end || ' We will update you here.');
  return public.complaint_json(c, v_behalf);
end $$;
revoke all on function public.complaint_create(jsonb, uuid, uuid, text), public.complaint_customer_visible(public.complaints) from public, anon, authenticated;

create or replace function public.submit_complaint(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_uid uuid := public.require_user();
begin
  if not exists (select 1 from public.profiles where id = v_uid and role = 'customer') then
    raise exception 'Only customers can raise a complaint.' using errcode = '42501', hint = 'FORBIDDEN';
  end if;
  perform public.check_rate_limit('complaint', 5, interval '1 hour');
  return public.complaint_create(p, v_uid, v_uid, 'customer');
end $$;

create function public.staff_submit_complaint(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_uid uuid := public.require_permission('complaints.create'); v_customer uuid := nullif(p ->> 'customerId', '')::uuid;
begin
  if v_customer is null or not exists (select 1 from public.profiles where id = v_customer and role = 'customer' and deleted_at is null) then
    raise exception 'Choose the customer this complaint is for.' using errcode = 'P0001', hint = 'COMPLAINT_INVALID';
  end if;
  perform public.check_rate_limit('complaint_staff', 60, interval '1 hour');
  return public.complaint_create(p, v_customer, v_uid, case when public.is_admin() then 'admin' else 'manager' end);
end $$;

create function public.staff_search_customers(p_query text, p_limit integer default 10) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_like text := '%' || public.escape_like(btrim(coalesce(p_query, ''))) || '%';
begin
  perform public.require_permission('complaints.create');
  if char_length(btrim(coalesce(p_query, ''))) < 2 then return '[]'::jsonb; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'name', x.name, 'phone', x.phone, 'email', x.email,
        'suspended', x.blocked_at is not null) order by x.name)
    from (select * from public.profiles p where p.role = 'customer' and p.deleted_at is null
            and (p.name ilike v_like or p.phone ilike v_like or p.email ilike v_like)
          order by p.name limit least(greatest(coalesce(p_limit, 10), 1), 25)) x), '[]'::jsonb);
end $$;

grant execute on function public.staff_submit_complaint(jsonb), public.staff_search_customers(text, integer) to authenticated;
