-- Customer complaints: ticket workflow, business-hours SLA, escalation, internal/external comments.
--
--   customer raises a complaint -> managers with complaints.view are notified and may act
--   (any of them: shared pool) -> 6 WORKING hours later an unresolved complaint is escalated to
--   Admin automatically. Admin can see and act on every complaint at every stage.
--   Internal comments never reach a customer: not through RPCs, not through direct table reads.
set check_function_bodies = off;

-- ===== SLA configuration (business hours, working days, holidays, timezone) =====
create table public.sla_settings (
  id boolean primary key default true check (id),
  timezone text not null default 'Asia/Dhaka',
  work_days integer[] not null default '{6,7,1,2,3,4}',        -- ISO weekdays (Mon=1 .. Sun=7): Sat-Thu
  day_start time not null default '10:00',
  day_end time not null default '19:00',
  sla_hours numeric(5,2) not null default 6 check (sla_hours > 0 and sla_hours <= 240),
  ticket_prefix text not null default 'TT' check (ticket_prefix ~ '^[A-Z0-9]{1,6}$'),
  updated_at timestamptz not null default now(),
  check (day_start < day_end),
  check (cardinality(work_days) between 1 and 7 and work_days <@ array[1,2,3,4,5,6,7])
);
insert into public.sla_settings default values;

create table public.sla_holidays (
  day date primary key,
  label text not null default ''
);

create function public.sla_settings_guard() returns trigger language plpgsql as $$
begin
  if not exists (select 1 from pg_timezone_names where name = new.timezone) then
    raise exception 'Unknown timezone.' using errcode = 'P0001', hint = 'SLA_INVALID';
  end if;
  new.updated_at := now();
  return new;
end $$;
create trigger sla_settings_guard before insert or update on public.sla_settings
  for each row execute function public.sla_settings_guard();

-- Moves p_from forward by p_seconds of WORKING time (only inside the daily window of a working,
-- non-holiday day, in the configured timezone). Not a wall-clock timer.
create function public.add_working_time(p_from timestamptz, p_seconds numeric) returns timestamptz
language plpgsql stable set search_path = public as $$
declare
  s public.sla_settings%rowtype;
  remaining numeric := greatest(p_seconds, 0);
  t timestamptz := p_from;
  d date; w_start timestamptz; w_end timestamptz; avail numeric; i integer := 0;
begin
  select * into s from public.sla_settings;
  loop
    i := i + 1;
    if i > 2000 then return p_from + make_interval(secs => greatest(p_seconds, 0)::double precision); end if;   -- misconfigured calendar: fail safe
    d := (t at time zone s.timezone)::date;
    if extract(isodow from d)::int = any (s.work_days) and not exists (select 1 from public.sla_holidays h where h.day = d) then
      w_start := (d + s.day_start) at time zone s.timezone;
      w_end := (d + s.day_end) at time zone s.timezone;
      if t < w_start then t := w_start; end if;
      if t < w_end then
        avail := extract(epoch from (w_end - t));
        if remaining <= avail then
          return t + make_interval(secs => remaining::double precision);
        end if;
        remaining := remaining - avail;
      end if;
    end if;
    t := ((d + 1) + s.day_start) at time zone s.timezone;
  end loop;
end $$;

create function public.sla_due_from(p_from timestamptz) returns timestamptz
language sql stable set search_path = public as $$
  select public.add_working_time(p_from, (select sla_hours * 3600 from public.sla_settings))
$$;

create function public.admin_get_sla_settings() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.require_admin();
  return (select jsonb_build_object('timezone', s.timezone, 'workDays', to_jsonb(s.work_days),
      'dayStart', to_char(s.day_start, 'HH24:MI'), 'dayEnd', to_char(s.day_end, 'HH24:MI'),
      'slaHours', s.sla_hours, 'ticketPrefix', s.ticket_prefix,
      'holidays', coalesce((select jsonb_agg(jsonb_build_object('day', h.day, 'label', h.label) order by h.day)
                              from public.sla_holidays h), '[]'::jsonb))
            from public.sla_settings s);
end $$;

create function public.admin_save_sla_settings(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform public.require_admin();
  begin
    update public.sla_settings set
      timezone = coalesce(nullif(btrim(p ->> 'timezone'), ''), timezone),
      work_days = case when p ? 'workDays' then coalesce((select array_agg(distinct x::int order by x::int) from jsonb_array_elements_text(p -> 'workDays') x), '{}') else work_days end,
      day_start = coalesce(nullif(p ->> 'dayStart', '')::time, day_start),
      day_end = coalesce(nullif(p ->> 'dayEnd', '')::time, day_end),
      sla_hours = coalesce(nullif(p ->> 'slaHours', '')::numeric, sla_hours),
      ticket_prefix = coalesce(upper(nullif(btrim(p ->> 'ticketPrefix'), '')), ticket_prefix);
  exception when check_violation or invalid_text_representation or invalid_datetime_format or numeric_value_out_of_range then
    raise exception 'Those working-hour settings are not valid.' using errcode = 'P0001', hint = 'SLA_INVALID';
  end;
  return public.admin_get_sla_settings();
end $$;

create function public.admin_add_holiday(p_day date, p_label text default '') returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform public.require_admin();
  insert into public.sla_holidays(day, label) values (p_day, left(btrim(coalesce(p_label, '')), 80))
  on conflict (day) do update set label = excluded.label;
  return public.admin_get_sla_settings();
end $$;

create function public.admin_remove_holiday(p_day date) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform public.require_admin();
  delete from public.sla_holidays where day = p_day;
  return public.admin_get_sla_settings();
end $$;

-- ===== categories =====
create table public.complaint_categories (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  sort integer not null default 0,
  active boolean not null default true
);
create table public.complaint_subcategories (
  id uuid primary key default gen_random_uuid(),
  category_id uuid not null references public.complaint_categories (id) on delete cascade,
  name text not null,
  sort integer not null default 0,
  active boolean not null default true,
  unique (category_id, name)
);
do $$
declare c uuid; r record;
begin
  for r in select * from (values
    (1, 'Order & Delivery',     array['Late delivery', 'Wrong item received', 'Damaged item', 'Item missing from order']),
    (2, 'Payment & Refund',     array['Paid but order not placed', 'Refund delay', 'Wrong amount charged']),
    (3, 'Tailoring & Stitching',array['Poor stitching quality', 'Measurement mismatch', 'Tailoring delay']),
    (4, 'Product Quality',      array['Fabric quality', 'Colour mismatch', 'Size or fit problem']),
    (5, 'Account & App',        array['Cannot sign in', 'App problem', 'Profile or data issue']),
    (6, 'Other',                array['Other'])) v(sort, name, subs) order by 1 loop
    insert into public.complaint_categories(name, sort) values (r.name, r.sort) returning id into c;
    insert into public.complaint_subcategories(category_id, name, sort)
      select c, s, o from unnest(r.subs) with ordinality as x(s, o);
  end loop;
end $$;

-- ===== complaints =====
create table public.complaint_counters (day date primary key, last integer not null);

create table public.complaints (
  id uuid primary key default gen_random_uuid(),
  ticket_no text not null,
  customer_id uuid not null references public.profiles (id) on delete restrict,
  category_id uuid not null references public.complaint_categories (id),
  subcategory_id uuid not null references public.complaint_subcategories (id),
  order_id uuid references public.orders (id) on delete set null,
  subject text not null check (char_length(btrim(subject)) between 3 and 120),
  description text not null check (char_length(btrim(description)) between 10 and 2000),
  incident_at timestamptz not null,
  status text not null default 'open' check (status in ('open', 'in_progress', 'escalated', 'solved', 'closed')),
  assigned_level text not null default 'manager' check (assigned_level in ('manager', 'admin')),
  sla_due_at timestamptz,
  escalated_at timestamptz,
  escalation_reason text check (escalation_reason in ('manager', 'sla', 'no_manager')),
  first_response_at timestamptz,
  last_actor_id uuid references public.profiles (id),
  resolved_at timestamptz,
  resolved_by uuid references public.profiles (id),
  resolution text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index complaints_ticket_no_key on public.complaints (ticket_no);
create index complaints_customer_idx on public.complaints (customer_id, created_at desc);
create index complaints_status_idx on public.complaints (status, created_at desc);
create index complaints_sla_idx on public.complaints (sla_due_at) where status in ('open', 'in_progress') and assigned_level = 'manager';

create table public.complaint_comments (
  id uuid primary key default gen_random_uuid(),
  complaint_id uuid not null references public.complaints (id) on delete cascade,
  author_id uuid references public.profiles (id),
  author_role text not null check (author_role in ('customer', 'manager', 'admin', 'system')),
  author_name text not null default '',
  visibility text not null check (visibility in ('external', 'internal')),
  kind text not null default 'message' check (kind in ('message', 'solution', 'system')),
  body text not null check (char_length(btrim(body)) between 1 and 2000),
  created_at timestamptz not null default now(),
  check (author_role <> 'customer' or visibility = 'external')     -- a customer can never write or hold an internal note
);
create index complaint_comments_idx on public.complaint_comments (complaint_id, created_at);

create table public.complaint_attachments (
  id uuid primary key default gen_random_uuid(),
  complaint_id uuid not null references public.complaints (id) on delete cascade,
  comment_id uuid references public.complaint_comments (id) on delete cascade,
  uploaded_by uuid not null references public.profiles (id),
  visibility text not null check (visibility in ('external', 'internal')),
  url text not null,
  public_id text not null,
  created_at timestamptz not null default now(),
  unique (public_id)
);
create index complaint_attachments_idx on public.complaint_attachments (complaint_id, created_at);

create table public.complaint_events (
  id uuid primary key default gen_random_uuid(),
  complaint_id uuid not null references public.complaints (id) on delete cascade,
  kind text not null,
  from_status text,
  to_status text,
  actor_id uuid,
  actor_role text,
  visibility text not null default 'external' check (visibility in ('external', 'internal')),
  note text not null default '',
  created_at timestamptz not null default now()
);
create index complaint_events_idx on public.complaint_events (complaint_id, created_at);

create trigger complaint_comments_immutable before update or delete on public.complaint_comments
  for each row execute function public.forbid_mutation();
create trigger complaint_attachments_immutable before update or delete on public.complaint_attachments
  for each row execute function public.forbid_mutation();
create trigger complaint_events_immutable before update or delete on public.complaint_events
  for each row execute function public.forbid_mutation();
create trigger complaints_touch before update on public.complaints
  for each row execute function public.touch_updated_at();

alter table public.sla_settings enable row level security;
alter table public.sla_holidays enable row level security;
alter table public.complaint_categories enable row level security;
alter table public.complaint_subcategories enable row level security;
alter table public.complaint_counters enable row level security;
alter table public.complaints enable row level security;
alter table public.complaint_comments enable row level security;
alter table public.complaint_attachments enable row level security;
alter table public.complaint_events enable row level security;

-- Defence in depth: direct reads obey the same visibility rules as the RPCs.
create policy complaints_select on public.complaints for select to authenticated
  using (customer_id = auth.uid() or public.has_permission('complaints.view'));
create policy complaint_comments_select on public.complaint_comments for select to authenticated
  using ((visibility = 'external' and exists (select 1 from public.complaints c where c.id = complaint_id and c.customer_id = auth.uid()))
      or (public.has_permission('complaints.view') and (visibility = 'external' or public.has_permission('complaints.internal'))));
create policy complaint_attachments_select on public.complaint_attachments for select to authenticated
  using ((visibility = 'external' and exists (select 1 from public.complaints c where c.id = complaint_id and c.customer_id = auth.uid()))
      or (public.has_permission('complaints.view') and (visibility = 'external' or public.has_permission('complaints.internal'))));
create policy complaint_events_select on public.complaint_events for select to authenticated
  using ((visibility = 'external' and exists (select 1 from public.complaints c where c.id = complaint_id and c.customer_id = auth.uid()))
      or (public.has_permission('complaints.view') and (visibility = 'external' or public.has_permission('complaints.internal'))));
create policy complaint_categories_select on public.complaint_categories for select to authenticated using (true);
create policy complaint_subcategories_select on public.complaint_subcategories for select to authenticated using (true);

revoke all on public.sla_settings, public.sla_holidays, public.complaint_categories, public.complaint_subcategories,
  public.complaint_counters, public.complaints, public.complaint_comments, public.complaint_attachments,
  public.complaint_events from public, anon, authenticated;
grant all on public.sla_settings, public.sla_holidays, public.complaint_categories, public.complaint_subcategories,
  public.complaint_counters, public.complaints, public.complaint_comments, public.complaint_attachments,
  public.complaint_events to service_role;
grant select on public.complaints, public.complaint_comments, public.complaint_attachments, public.complaint_events,
  public.complaint_categories, public.complaint_subcategories to authenticated;

-- ===== notification helpers (internal) =====
create function public.notify_permission_holders(p_permission text, p_title text, p_body text) returns integer
language plpgsql security definer set search_path = public as $$
declare n integer := 0; r record;
begin
  for r in select p.id from public.profiles p
             join public.manager_accounts ma on ma.user_id = p.id
             join public.manager_roles mr on mr.id = ma.role_id
            where p.role = 'manager' and p.deleted_at is null and p.blocked_at is null and p_permission = any (mr.permissions) loop
    perform public.notify(r.id, p_title, p_body);
    n := n + 1;
  end loop;
  return n;
end $$;

create function public.notify_admins(p_title text, p_body text) returns void
language plpgsql security definer set search_path = public as $$
declare r record;
begin
  for r in select id from public.profiles where role = 'admin' and deleted_at is null loop
    perform public.notify(r.id, p_title, p_body);
  end loop;
end $$;

-- ===== ticket id: TT-C + YYYYMMDD + 6-digit serial =====
-- The counter row is locked by the INSERT .. ON CONFLICT, so simultaneous submissions queue up
-- and each gets the next number; the unique index on ticket_no is the final guarantee.
create function public.next_complaint_ticket() returns text
language plpgsql security definer set search_path = public as $$
declare s public.sla_settings%rowtype; d date; n integer;
begin
  select * into s from public.sla_settings;
  d := (now() at time zone s.timezone)::date;
  insert into public.complaint_counters(day, last) values (d, 1)
  on conflict (day) do update set last = public.complaint_counters.last + 1
  returning last into n;
  if n > 999999 then
    raise exception 'Too many complaints today. Please try again tomorrow.' using errcode = 'P0001', hint = 'TICKET_LIMIT';
  end if;
  return s.ticket_prefix || '-C' || to_char(d, 'YYYYMMDD') || lpad(n::text, 6, '0');
end $$;

-- ===== attachments (Cloudinary assets issued to the caller by cloudinary-sign) =====
create function public.complaint_attach(p_complaint uuid, p_comment uuid, p_uid uuid, p_atts jsonb, p_visibility text) returns integer
language plpgsql security definer set search_path = public as $$
declare a jsonb; n integer := 0; v_url text; v_pid text;
begin
  if p_atts is null or jsonb_typeof(p_atts) <> 'array' or jsonb_array_length(p_atts) = 0 then return 0; end if;
  if jsonb_array_length(p_atts) > 5 then
    raise exception 'You can attach up to 5 files at a time.' using errcode = 'P0001', hint = 'ATTACHMENT_INVALID';
  end if;
  if (select count(*) from public.complaint_attachments where complaint_id = p_complaint) + jsonb_array_length(p_atts) > 30 then
    raise exception 'This complaint has reached its attachment limit.' using errcode = 'P0001', hint = 'ATTACHMENT_INVALID';
  end if;
  for a in select * from jsonb_array_elements(p_atts) loop
    v_url := a ->> 'url'; v_pid := a ->> 'publicId';
    if v_url is null or v_pid is null or not public.cloudinary_url_ok(v_url, v_pid, 'toptailers/complaints/')
       or not exists (select 1 from public.image_upload_tickets t where t.public_id = v_pid and t.issued_to = p_uid) then
      raise exception 'One of the attachments is not valid. Please upload it again.' using errcode = 'P0001', hint = 'ATTACHMENT_INVALID';
    end if;
    begin
      insert into public.complaint_attachments(complaint_id, comment_id, uploaded_by, visibility, url, public_id)
      values (p_complaint, p_comment, p_uid, p_visibility, v_url, v_pid);
    exception when unique_violation then
      raise exception 'That file is already attached.' using errcode = 'P0001', hint = 'ATTACHMENT_INVALID';
    end;
    n := n + 1;
  end loop;
  return n;
end $$;

-- Uploaded assets that are attached to a complaint must never be treated as orphans.
create or replace function public.queue_orphaned_uploads(p_older_than interval default interval '1 hour') returns integer
language plpgsql security definer set search_path = public as $$
declare n integer;
begin
  insert into public.image_cleanup_queue(public_id)
  select t.public_id from public.image_upload_tickets t
   where t.issued_at < now() - p_older_than
     and not exists (select 1 from public.product_images pi where pi.public_id = t.public_id)
     and not exists (select 1 from public.profiles pr where pr.profile_image_public_id = t.public_id)
     and not exists (select 1 from public.complaint_attachments ca where ca.public_id = t.public_id)
  on conflict do nothing;
  get diagnostics n = row_count;
  delete from public.image_upload_tickets t where t.issued_at < now() - p_older_than;
  return n;
end $$;

create or replace function public.claim_cloudinary_cleanup(p_limit integer default 20) returns text[]
language plpgsql security definer set search_path = public as $$
declare ids text[];
begin
  delete from public.image_cleanup_queue q
   where exists (select 1 from public.order_items oi where oi.image_url like '%' || public.escape_like(q.public_id) || '%')
      or exists (select 1 from public.product_images pi where pi.public_id = q.public_id)
      or exists (select 1 from public.profiles pr where pr.profile_image_public_id = q.public_id)
      or exists (select 1 from public.complaint_attachments ca where ca.public_id = q.public_id);
  select coalesce(array_agg(public_id), '{}') into ids
    from (select public_id from public.image_cleanup_queue where attempts < 5 order by queued_at limit greatest(p_limit, 1)) s;
  return ids;
end $$;

-- ===== JSON =====
create function public.complaint_json(c public.complaints, p_staff boolean) returns jsonb
language sql stable set search_path = public as $$
  select jsonb_build_object(
    'id', c.id, 'ticketNo', c.ticket_no, 'subject', c.subject, 'description', c.description,
    'category', (select name from public.complaint_categories where id = c.category_id),
    'subcategory', (select name from public.complaint_subcategories where id = c.subcategory_id),
    'categoryId', c.category_id, 'subcategoryId', c.subcategory_id,
    'incidentAt', c.incident_at, 'status', c.status, 'createdAt', c.created_at, 'updatedAt', c.updated_at,
    'orderReference', (select o.reference from public.orders o where o.id = c.order_id),
    'resolution', c.resolution, 'resolvedAt', c.resolved_at)
  || case when p_staff then jsonb_build_object(
      'customerId', c.customer_id,
      'customerName', (select name from public.profiles where id = c.customer_id),
      'customerPhone', (select phone from public.profiles where id = c.customer_id),
      'customerEmail', (select email from public.profiles where id = c.customer_id),
      'assignedLevel', c.assigned_level, 'slaDueAt', c.sla_due_at, 'escalatedAt', c.escalated_at,
      'escalationReason', c.escalation_reason, 'firstResponseAt', c.first_response_at,
      'lastActorName', (select name from public.profiles where id = c.last_actor_id))
    else '{}'::jsonb end
$$;

create function public.complaint_comments_json(p_complaint uuid, p_internal boolean) returns jsonb
language sql stable set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', m.id, 'authorRole', m.author_role, 'authorName', m.author_name, 'visibility', m.visibility,
    'kind', m.kind, 'body', m.body, 'createdAt', m.created_at,
    'attachments', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'url', a.url, 'publicId', a.public_id) order by a.created_at)
                               from public.complaint_attachments a where a.comment_id = m.id), '[]'::jsonb)) order by m.created_at, m.id), '[]'::jsonb)
  from public.complaint_comments m
  where m.complaint_id = p_complaint and (m.visibility = 'external' or p_internal)
$$;

create function public.complaint_events_json(p_complaint uuid, p_internal boolean) returns jsonb
language sql stable set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'kind', e.kind, 'fromStatus', e.from_status,
    'toStatus', e.to_status, 'note', e.note, 'createdAt', e.created_at) order by e.created_at, e.id), '[]'::jsonb)
  from public.complaint_events e
  where e.complaint_id = p_complaint and (e.visibility = 'external' or p_internal)
$$;

-- ===== SLA escalation =====
create function public.escalate_overdue_complaints() returns integer
language plpgsql security definer set search_path = public as $$
declare r record; n integer := 0; v_hours numeric;
begin
  select sla_hours into v_hours from public.sla_settings;
  for r in select id, ticket_no, status from public.complaints
            where assigned_level = 'manager' and status in ('open', 'in_progress') and sla_due_at is not null and sla_due_at <= now()
            order by sla_due_at for update skip locked loop
    update public.complaints set status = 'escalated', assigned_level = 'admin', escalated_at = now(),
           escalation_reason = 'sla', sla_due_at = null where id = r.id;
    insert into public.complaint_comments(complaint_id, author_role, author_name, visibility, kind, body)
    values (r.id, 'system', 'System', 'internal', 'system',
            'The ' || trim(trailing '.' from trim(trailing '0' from v_hours::text)) || '-working-hour limit passed without a resolution. Escalated to Admin automatically.');
    insert into public.complaint_events(complaint_id, kind, from_status, to_status, actor_role, visibility, note)
    values (r.id, 'escalated', r.status, 'escalated', 'system', 'external', 'Your complaint was passed to the shop admin for review.');
    perform public.notify_admins('Complaint escalated: ' || r.ticket_no, 'No manager resolved it within the working-hour limit. Please review it.');
    n := n + 1;
  end loop;
  return n;
end $$;

-- ===== categories for the form =====
create function public.complaint_categories_list() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.require_user();
  return coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name,
      'subcategories', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name) order by s.sort, s.name)
                                   from public.complaint_subcategories s where s.category_id = c.id and s.active), '[]'::jsonb))
      order by c.sort, c.name) from public.complaint_categories c where c.active), '[]'::jsonb);
end $$;

-- ===== customer: raise a complaint =====
create function public.submit_complaint(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := public.require_user();
  v_name text; v_cat uuid := nullif(p ->> 'categoryId', '')::uuid; v_sub uuid := nullif(p ->> 'subcategoryId', '')::uuid;
  v_subject text := btrim(coalesce(p ->> 'subject', '')); v_desc text := btrim(coalesce(p ->> 'description', ''));
  v_incident timestamptz; v_order uuid := nullif(p ->> 'orderId', '')::uuid;
  v_ticket text; c public.complaints%rowtype; v_managers integer; v_level text := 'manager';
begin
  if not exists (select 1 from public.profiles where id = v_uid and role = 'customer') then
    raise exception 'Only customers can raise a complaint.' using errcode = '42501', hint = 'FORBIDDEN';
  end if;
  perform public.check_rate_limit('complaint', 5, interval '1 hour');
  if v_cat is null or not exists (select 1 from public.complaint_categories where id = v_cat and active) then
    raise exception 'Please choose a complaint category.' using errcode = 'P0001', hint = 'COMPLAINT_INVALID';
  end if;
  if v_sub is null or not exists (select 1 from public.complaint_subcategories where id = v_sub and category_id = v_cat and active) then
    raise exception 'Please choose a subcategory.' using errcode = 'P0001', hint = 'COMPLAINT_INVALID';
  end if;
  if char_length(v_subject) not between 3 and 120 then
    raise exception 'Enter a short subject (3 to 120 characters).' using errcode = 'P0001', hint = 'COMPLAINT_INVALID';
  end if;
  if char_length(v_desc) not between 10 and 2000 then
    raise exception 'Describe the problem in 10 to 2000 characters.' using errcode = 'P0001', hint = 'COMPLAINT_INVALID';
  end if;
  begin
    v_incident := (p ->> 'incidentAt')::timestamptz;
  exception when others then v_incident := null; end;
  if v_incident is null or v_incident > now() + interval '5 minutes' or v_incident < now() - interval '1 year' then
    raise exception 'Enter when it happened (not in the future, within the last year).' using errcode = 'P0001', hint = 'COMPLAINT_INVALID';
  end if;
  if v_order is not null and not exists (select 1 from public.orders o where o.id = v_order and o.user_id = v_uid and not o.awaiting_payment) then
    raise exception 'That order was not found.' using errcode = 'P0001', hint = 'COMPLAINT_INVALID';
  end if;

  select count(*) into v_managers from public.profiles p
    join public.manager_accounts ma on ma.user_id = p.id join public.manager_roles r on r.id = ma.role_id
   where p.role = 'manager' and p.deleted_at is null and p.blocked_at is null and 'complaints.act' = any (r.permissions);
  if v_managers = 0 then v_level := 'admin'; end if;

  v_ticket := public.next_complaint_ticket();
  insert into public.complaints(ticket_no, customer_id, category_id, subcategory_id, order_id, subject, description, incident_at,
                                assigned_level, sla_due_at, status, escalated_at, escalation_reason)
  values (v_ticket, v_uid, v_cat, v_sub, v_order, v_subject, v_desc, v_incident, v_level,
          case when v_level = 'manager' then public.sla_due_from(now()) end,
          case when v_level = 'manager' then 'open' else 'escalated' end,
          case when v_level = 'admin' then now() end, case when v_level = 'admin' then 'no_manager' end)
  returning * into c;
  perform public.complaint_attach(c.id, null, v_uid, p -> 'attachments', 'external');
  insert into public.complaint_events(complaint_id, kind, to_status, actor_id, actor_role, note)
  values (c.id, 'created', c.status, v_uid, 'customer', 'Complaint received.');

  select name into v_name from public.profiles where id = v_uid;
  if v_level = 'manager' then
    perform public.notify_permission_holders('complaints.view', 'New complaint ' || v_ticket, v_subject || ' (from ' || v_name || ')');
  else
    perform public.notify_admins('New complaint ' || v_ticket, v_subject || ' (from ' || v_name || '). No manager is available.');
  end if;
  perform public.notify(v_uid, 'Complaint received', 'Your complaint ' || v_ticket || ' was received. We will update you here.');
  return public.complaint_json(c, false);
end $$;

-- ===== reads =====
create function public.my_complaints() returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform public.require_user();
  perform public.escalate_overdue_complaints();
  return coalesce((select jsonb_agg(public.complaint_json(c, false) order by c.created_at desc)
                     from public.complaints c where c.customer_id = auth.uid()), '[]'::jsonb);
end $$;

create function public.list_complaints(p_status text default null, p_search text default null, p_limit integer default 50, p_offset integer default 0) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_like text := case when nullif(btrim(coalesce(p_search, '')), '') is null then null
                            else '%' || public.escape_like(btrim(p_search)) || '%' end;
begin
  perform public.require_permission('complaints.view');
  perform public.escalate_overdue_complaints();
  return jsonb_build_object(
    'counts', (select coalesce(jsonb_object_agg(status, n), '{}'::jsonb) from (select status, count(*) n from public.complaints group by status) s),
    'items', coalesce((select jsonb_agg(public.complaint_json(c, true) order by c.created_at desc) from (
        select * from public.complaints c
         where (p_status is null or c.status = p_status)
           and (v_like is null or c.ticket_no ilike v_like or c.subject ilike v_like
                or exists (select 1 from public.profiles pr where pr.id = c.customer_id and (pr.name ilike v_like or pr.phone ilike v_like)))
         order by c.created_at desc limit least(greatest(p_limit, 1), 200) offset greatest(p_offset, 0)) c), '[]'::jsonb));
end $$;

create function public.get_complaint(p_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := public.require_user(); c public.complaints%rowtype;
  v_staff boolean := public.has_permission('complaints.view'); v_internal boolean := public.has_permission('complaints.internal');
begin
  perform public.escalate_overdue_complaints();
  select * into c from public.complaints where id = p_id;
  if not found or not (c.customer_id = v_uid or v_staff) then
    raise exception 'Complaint not found.' using errcode = 'P0001', hint = 'COMPLAINT_NOT_FOUND';
  end if;
  -- A customer who is also somehow staff is still shown the staff view only for OTHER people's complaints.
  if c.customer_id = v_uid then v_staff := false; v_internal := false; end if;
  return public.complaint_json(c, v_staff) || jsonb_build_object(
    'comments', public.complaint_comments_json(c.id, v_internal),
    'events', public.complaint_events_json(c.id, v_internal),
    'attachments', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'url', a.url, 'publicId', a.public_id, 'visibility', a.visibility,
                                'commentId', a.comment_id, 'createdAt', a.created_at) order by a.created_at)
                               from public.complaint_attachments a
                              where a.complaint_id = c.id and (a.visibility = 'external' or v_internal)), '[]'::jsonb),
    'canAct', case when c.status = 'closed' then public.is_admin()
                   when public.is_admin() then true
                   else v_staff and c.assigned_level = 'manager' and public.has_permission('complaints.act') end,
    'canInternal', v_internal,
    'canEscalate', v_staff and not public.is_admin() and c.assigned_level = 'manager' and c.status in ('open', 'in_progress')
                   and public.has_permission('complaints.act') and v_internal);
end $$;

-- ===== actions =====
-- Shared guard for staff actions. Managers act only while the complaint is at manager level.
create function public.complaint_staff_guard(c public.complaints) returns text
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.require_staff();
  if public.is_admin() then return 'admin'; end if;
  if not public.has_permission('complaints.act') then
    raise exception 'You do not have permission to do this.' using errcode = '42501', hint = 'FORBIDDEN';
  end if;
  if c.status = 'closed' then
    raise exception 'This complaint is closed.' using errcode = 'P0001', hint = 'COMPLAINT_CLOSED';
  end if;
  if c.assigned_level <> 'manager' or c.status = 'escalated' then
    raise exception 'This complaint is now with the admin.' using errcode = '42501', hint = 'COMPLAINT_WITH_ADMIN';
  end if;
  return 'manager';
end $$;

create function public.add_complaint_comment(p_id uuid, p_body text, p_visibility text default 'external', p_attachments jsonb default '[]'::jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := public.require_user(); c public.complaints%rowtype; v_role text; v_name text;
  v_body text := btrim(coalesce(p_body, '')); v_vis text := coalesce(p_visibility, 'external'); v_cid uuid;
begin
  if char_length(v_body) not between 1 and 2000 then
    raise exception 'Write a message (up to 2000 characters).' using errcode = 'P0001', hint = 'COMMENT_INVALID';
  end if;
  if v_vis not in ('external', 'internal') then
    raise exception 'Invalid comment type.' using errcode = 'P0001', hint = 'COMMENT_INVALID';
  end if;
  perform public.check_rate_limit('complaint_comment', 30, interval '1 hour');
  select * into c from public.complaints where id = p_id for update;
  if not found or not (c.customer_id = v_uid or public.has_permission('complaints.view')) then
    raise exception 'Complaint not found.' using errcode = 'P0001', hint = 'COMPLAINT_NOT_FOUND';
  end if;
  select name into v_name from public.profiles where id = v_uid;

  if c.customer_id = v_uid then
    v_role := 'customer';
    if v_vis <> 'external' then
      raise exception 'You do not have permission to do this.' using errcode = '42501', hint = 'FORBIDDEN';
    end if;
    if c.status = 'closed' then
      raise exception 'This complaint is closed. Please raise a new one.' using errcode = 'P0001', hint = 'COMPLAINT_CLOSED';
    end if;
  else
    v_role := public.complaint_staff_guard(c);
    if v_vis = 'internal' and not public.has_permission('complaints.internal') then
      raise exception 'You do not have permission to do this.' using errcode = '42501', hint = 'FORBIDDEN';
    end if;
    if c.status = 'closed' and v_vis = 'external' then
      raise exception 'This complaint is closed.' using errcode = 'P0001', hint = 'COMPLAINT_CLOSED';
    end if;
  end if;

  insert into public.complaint_comments(complaint_id, author_id, author_role, author_name, visibility, body)
  values (c.id, v_uid, v_role, v_name, v_vis, v_body) returning id into v_cid;
  perform public.complaint_attach(c.id, v_cid, v_uid, p_attachments, v_vis);

  if v_role = 'customer' then
    if c.status = 'solved' then
      -- A reply after "solved" reopens the ticket with a fresh working-hour window.
      update public.complaints set status = 'open', assigned_level = 'manager', resolved_at = null, resolved_by = null,
             sla_due_at = public.sla_due_from(now()) where id = c.id;
      insert into public.complaint_events(complaint_id, kind, from_status, to_status, actor_id, actor_role, note)
      values (c.id, 'reopened', 'solved', 'open', v_uid, 'customer', 'You replied, so the complaint was reopened.');
      perform public.notify_permission_holders('complaints.view', 'Complaint reopened ' || c.ticket_no, 'The customer replied after it was marked solved.');
    else
      perform public.notify_permission_holders('complaints.view', 'Customer replied ' || c.ticket_no, left(v_body, 120));
      if c.assigned_level = 'admin' then perform public.notify_admins('Customer replied ' || c.ticket_no, left(v_body, 120)); end if;
    end if;
  else
    update public.complaints set last_actor_id = v_uid,
           first_response_at = coalesce(first_response_at, case when v_vis = 'external' then now() end),
           status = case when status = 'open' then 'in_progress' else status end where id = c.id;
    if v_vis = 'external' then
      perform public.notify(c.customer_id, 'Update on ' || c.ticket_no, left(v_body, 120));
    end if;
  end if;
  return public.get_complaint(c.id);
end $$;

create function public.add_complaint_attachments(p_id uuid, p_attachments jsonb, p_visibility text default 'external') returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if p_attachments is null or jsonb_typeof(p_attachments) <> 'array' or jsonb_array_length(p_attachments) = 0 then
    raise exception 'Choose at least one file.' using errcode = 'P0001', hint = 'ATTACHMENT_INVALID';
  end if;
  return public.add_complaint_comment(p_id, 'Attached ' || jsonb_array_length(p_attachments) || ' file(s).', p_visibility, p_attachments);
end $$;

create function public.resolve_complaint(p_id uuid, p_status text, p_solution text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := public.require_user(); c public.complaints%rowtype; v_role text; v_name text; v_sol text := btrim(coalesce(p_solution, ''));
begin
  if p_status not in ('solved', 'closed') then
    raise exception 'Choose Solved or Closed.' using errcode = 'P0001', hint = 'COMPLAINT_INVALID';
  end if;
  if char_length(v_sol) not between 5 and 2000 then
    raise exception 'Write the solution (5 to 2000 characters).' using errcode = 'P0001', hint = 'COMMENT_INVALID';
  end if;
  select * into c from public.complaints where id = p_id for update;
  if not found or not public.has_permission('complaints.view') then
    raise exception 'Complaint not found.' using errcode = 'P0001', hint = 'COMPLAINT_NOT_FOUND';
  end if;
  v_role := public.complaint_staff_guard(c);
  if c.status = 'closed' then
    raise exception 'This complaint is already closed.' using errcode = 'P0001', hint = 'COMPLAINT_CLOSED';
  end if;
  select name into v_name from public.profiles where id = v_uid;
  insert into public.complaint_comments(complaint_id, author_id, author_role, author_name, visibility, kind, body)
  values (c.id, v_uid, v_role, v_name, 'external', 'solution', v_sol);
  update public.complaints set status = p_status, resolution = v_sol, resolved_at = now(), resolved_by = v_uid,
         last_actor_id = v_uid, sla_due_at = null, first_response_at = coalesce(first_response_at, now()) where id = c.id;
  insert into public.complaint_events(complaint_id, kind, from_status, to_status, actor_id, actor_role, note)
  values (c.id, p_status, c.status, p_status, v_uid, v_role, case p_status when 'solved' then 'Marked as solved.' else 'Closed.' end);
  perform public.notify(c.customer_id, 'Complaint ' || p_status || ': ' || c.ticket_no, left(v_sol, 120));
  return public.get_complaint(c.id);
end $$;

create function public.escalate_complaint(p_id uuid, p_note text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := public.require_user(); c public.complaints%rowtype; v_name text; v_note text := btrim(coalesce(p_note, ''));
begin
  perform public.require_permission('complaints.act');
  if public.is_admin() then
    raise exception 'Admins already have full access to this complaint.' using errcode = 'P0001', hint = 'COMPLAINT_INVALID';
  end if;
  -- Escalation is done with an internal comment only; it must be allowed to write one.
  if not public.has_permission('complaints.internal') then
    raise exception 'You do not have permission to do this.' using errcode = '42501', hint = 'FORBIDDEN';
  end if;
  if char_length(v_note) not between 5 and 2000 then
    raise exception 'Explain why you are escalating (internal note, 5 to 2000 characters).' using errcode = 'P0001', hint = 'COMMENT_INVALID';
  end if;
  select * into c from public.complaints where id = p_id for update;
  if not found then
    raise exception 'Complaint not found.' using errcode = 'P0001', hint = 'COMPLAINT_NOT_FOUND';
  end if;
  perform public.complaint_staff_guard(c);
  select name into v_name from public.profiles where id = v_uid;
  insert into public.complaint_comments(complaint_id, author_id, author_role, author_name, visibility, body)
  values (c.id, v_uid, 'manager', v_name, 'internal', v_note);
  update public.complaints set status = 'escalated', assigned_level = 'admin', escalated_at = now(), escalation_reason = 'manager',
         sla_due_at = null, last_actor_id = v_uid where id = c.id;
  insert into public.complaint_events(complaint_id, kind, from_status, to_status, actor_id, actor_role, note)
  values (c.id, 'escalated', c.status, 'escalated', v_uid, 'manager', 'Your complaint was passed to the shop admin for review.');
  perform public.notify_admins('Complaint escalated: ' || c.ticket_no, v_name || ': ' || left(v_note, 120));
  return public.get_complaint(c.id);
end $$;

-- Admin intervention: hand a complaint back to the managers (fresh working-hour window).
create function public.admin_return_complaint_to_managers(p_id uuid, p_note text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_uid uuid := public.require_admin(); c public.complaints%rowtype; v_note text := btrim(coalesce(p_note, ''));
begin
  select * into c from public.complaints where id = p_id for update;
  if not found then
    raise exception 'Complaint not found.' using errcode = 'P0001', hint = 'COMPLAINT_NOT_FOUND';
  end if;
  if c.status in ('solved', 'closed') then
    raise exception 'This complaint is already finished.' using errcode = 'P0001', hint = 'COMPLAINT_CLOSED';
  end if;
  if v_note <> '' then
    insert into public.complaint_comments(complaint_id, author_id, author_role, author_name, visibility, body)
    values (c.id, v_uid, 'admin', (select name from public.profiles where id = v_uid), 'internal', left(v_note, 2000));
  end if;
  update public.complaints set status = 'in_progress', assigned_level = 'manager', escalated_at = null, escalation_reason = null,
         sla_due_at = public.sla_due_from(now()), last_actor_id = v_uid where id = c.id;
  insert into public.complaint_events(complaint_id, kind, from_status, to_status, actor_id, actor_role, visibility, note)
  values (c.id, 'returned', c.status, 'in_progress', v_uid, 'admin', 'internal', 'Admin returned the complaint to the managers.');
  perform public.notify_permission_holders('complaints.view', 'Complaint returned ' || c.ticket_no, 'The admin sent it back to the managers.');
  return public.get_complaint(c.id);
end $$;

-- ===== privileges =====
revoke execute on function public.sla_settings_guard(), public.add_working_time(timestamptz, numeric), public.sla_due_from(timestamptz),
  public.admin_get_sla_settings(), public.admin_save_sla_settings(jsonb), public.admin_add_holiday(date, text),
  public.admin_remove_holiday(date), public.notify_permission_holders(text, text, text), public.notify_admins(text, text),
  public.next_complaint_ticket(), public.complaint_attach(uuid, uuid, uuid, jsonb, text),
  public.complaint_json(public.complaints, boolean), public.complaint_comments_json(uuid, boolean), public.complaint_events_json(uuid, boolean),
  public.escalate_overdue_complaints(), public.complaint_categories_list(), public.submit_complaint(jsonb), public.my_complaints(),
  public.list_complaints(text, text, integer, integer), public.get_complaint(uuid), public.complaint_staff_guard(public.complaints),
  public.add_complaint_comment(uuid, text, text, jsonb), public.add_complaint_attachments(uuid, jsonb, text),
  public.resolve_complaint(uuid, text, text), public.escalate_complaint(uuid, text), public.admin_return_complaint_to_managers(uuid, text)
  from public, anon, authenticated;
grant execute on function public.admin_get_sla_settings(), public.admin_save_sla_settings(jsonb), public.admin_add_holiday(date, text),
  public.admin_remove_holiday(date), public.complaint_categories_list(), public.submit_complaint(jsonb), public.my_complaints(),
  public.list_complaints(text, text, integer, integer), public.get_complaint(uuid),
  public.add_complaint_comment(uuid, text, text, jsonb), public.add_complaint_attachments(uuid, jsonb, text),
  public.resolve_complaint(uuid, text, text), public.escalate_complaint(uuid, text), public.admin_return_complaint_to_managers(uuid, text)
  to authenticated;
grant execute on function public.escalate_overdue_complaints(), public.add_working_time(timestamptz, numeric), public.sla_due_from(timestamptz) to service_role;

-- SLA sweep every 5 minutes when pg_cron is available (the RPCs above also sweep lazily, so escalation never depends on it alone).
do $$
begin
  if exists (select 1 from pg_available_extensions where name = 'pg_cron') then
    create extension if not exists pg_cron;
    perform cron.schedule('escalate-overdue-complaints', '*/5 * * * *', 'select public.escalate_overdue_complaints()');
  end if;
exception when others then
  raise notice 'pg_cron not scheduled: %', sqlerrm;
end $$;
