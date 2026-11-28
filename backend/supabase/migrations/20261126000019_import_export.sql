-- Migration 19: data export (orders, customers, complaints) and product bulk update.
-- Exports are read-only RPCs gated by reports.export (the admin holds every permission). Dates are calendar days in
-- Asia/Dhaka and at most 5000 rows come back (flagged when truncated). Product import validates EVERY row first and
-- applies all of them inside the one function call (one transaction) or none; success is reported only after it ran.

insert into public.permissions(key, label, description) values
  ('reports.export', 'Export data',          'Download order, customer, complaint and chat reports as CSV.'),
  ('products.import','Bulk update products', 'Update many products at once from a CSV list (price, availability, discount).')
on conflict (key) do nothing;
update public.manager_roles set permissions = (select array_agg(key order by key) from public.permissions)
 where name = 'Senior Manager' and is_system;

create function public.export_range(p jsonb, out v_start timestamptz, out v_end timestamptz) language plpgsql stable as $$
declare v_from date; v_to date;
begin
  begin v_from := nullif(p ->> 'from', '')::date; v_to := nullif(p ->> 'to', '')::date;
  exception when others then
    raise exception 'Enter valid dates.' using errcode = 'P0001', hint = 'FILTER_INVALID';
  end;
  if v_from is not null and v_to is not null and v_from > v_to then
    raise exception 'The start date must be before the end date.' using errcode = 'P0001', hint = 'FILTER_INVALID';
  end if;
  if v_from is not null then v_start := v_from::timestamp at time zone 'Asia/Dhaka'; end if;
  if v_to is not null then v_end := (v_to + 1)::timestamp at time zone 'Asia/Dhaka'; end if;
end $$;

create function public.admin_export_orders(p jsonb default '{}'::jsonb) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r record; v_status text := nullif(p ->> 'status', ''); v_rows jsonb; v_n integer;
begin
  perform public.require_permission('reports.export');
  if v_status is not null and v_status not in ('pending', 'confirmed', 'processing', 'completed', 'cancelled') then
    raise exception 'Unknown order status.' using errcode = 'P0001', hint = 'FILTER_INVALID';
  end if;
  select * into r from public.export_range(p);
  with f as (
    select o.* from public.orders o
     where (r.v_start is null or o.order_date >= r.v_start) and (r.v_end is null or o.order_date < r.v_end)
       and (v_status is null or o.status = v_status)
  )
  select (select count(*) from f), coalesce(jsonb_agg(jsonb_build_object(
      'reference', x.reference, 'date', x.order_date, 'customer', x.customer_name, 'phone', x.contact_phone,
      'address', x.shipping_address, 'status', x.status, 'subtotalMinor', x.subtotal_minor,
      'discountMinor', x.product_discount_minor + x.customer_discount_minor + x.voucher_discount_minor,
      'deliveryMinor', x.delivery_minor, 'totalMinor', x.total_minor,
      'paymentMethod', (select pm.method from public.payments pm where pm.order_id = x.id order by pm.created_at desc limit 1),
      'paymentStatus', (select pm.status from public.payments pm where pm.order_id = x.id order by pm.created_at desc limit 1)
    ) order by x.order_date desc), '[]'::jsonb)
    into v_n, v_rows
    from (select * from f order by order_date desc limit 5000) x;
  return jsonb_build_object('rows', v_rows, 'total', v_n, 'truncated', v_n > 5000);
end $$;

create function public.admin_export_customers(p jsonb default '{}'::jsonb) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r record; v_like text := case when nullif(btrim(coalesce(p ->> 'search', '')), '') is null then null
                                      else '%' || public.escape_like(btrim(p ->> 'search')) || '%' end;
        v_rows jsonb; v_n integer;
begin
  perform public.require_permission('reports.export');
  select * into r from public.export_range(p);
  with f as (
    select c.* from public.profiles c where c.role = 'customer' and c.deleted_at is null
       and (r.v_start is null or c.created_at >= r.v_start) and (r.v_end is null or c.created_at < r.v_end)
       and (v_like is null or c.name ilike v_like or c.email ilike v_like or c.phone ilike v_like)
  )
  select (select count(*) from f), coalesce(jsonb_agg(jsonb_build_object(
      'name', x.name, 'email', x.email, 'phone', x.phone, 'address', x.address, 'joined', x.created_at,
      'status', case when x.blocked_at is null then 'active' else 'suspended' end,
      'orders', (select count(*) from public.orders o where o.user_id = x.id and not o.awaiting_payment),
      'lifetimeSpendingMinor', coalesce((select sum(o.total_minor) from public.orders o join public.payments pm on pm.order_id = o.id
          where o.user_id = x.id and o.status = 'completed' and pm.status = 'successful'), 0)
    ) order by x.created_at desc), '[]'::jsonb)
    into v_n, v_rows
    from (select * from f order by created_at desc limit 5000) x;
  return jsonb_build_object('rows', v_rows, 'total', v_n, 'truncated', v_n > 5000);
end $$;

create function public.admin_export_complaints(p jsonb default '{}'::jsonb) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r record; v_status text := nullif(p ->> 'status', ''); v_rows jsonb; v_n integer;
begin
  perform public.require_permission('reports.export');
  if v_status is not null and v_status not in ('open', 'in_progress', 'escalated', 'solved', 'closed') then
    raise exception 'Unknown complaint status.' using errcode = 'P0001', hint = 'FILTER_INVALID';
  end if;
  select * into r from public.export_range(p);
  with f as (
    select c.* from public.complaints c
     where (r.v_start is null or c.created_at >= r.v_start) and (r.v_end is null or c.created_at < r.v_end)
       and (v_status is null or c.status = v_status)
  )
  select (select count(*) from f), coalesce(jsonb_agg(jsonb_build_object(
      'ticket', x.ticket_no, 'customer', (select name from public.profiles where id = x.customer_id),
      'phone', (select phone from public.profiles where id = x.customer_id),
      'category', (select name from public.complaint_categories where id = x.category_id),
      'subcategory', (select name from public.complaint_subcategories where id = x.subcategory_id),
      'subject', x.subject, 'status', x.status, 'raised', x.created_at, 'incident', x.incident_at, 'closed', x.closed_at,
      'officer', (select name from public.profiles where id = x.assigned_officer),
      'raisedBy', (select name from public.profiles where id = x.created_by), 'raisedByRole', x.created_by_role
    ) order by x.created_at desc), '[]'::jsonb)
    into v_n, v_rows
    from (select * from f order by created_at desc limit 5000) x;
  return jsonb_build_object('rows', v_rows, 'total', v_n, 'truncated', v_n > 5000);
end $$;

-- ===== product bulk update =====
-- Each row: {code, price (taka, optional), availability (yes/no, optional), discountKind (percent|fixed|none, optional), discountValue}
-- Price and fixed-discount amounts are in whole taka / taka with up to 2 decimals.
create function public.admin_import_products(p_rows jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  e jsonb := '[]'::jsonb; i integer; n integer; r jsonb; v_code text; v_price_txt text; v_price bigint; v_av text; v_kind text; v_val_txt text;
  v_val integer; pr public.products%rowtype; seen text[] := '{}'; v_new_price bigint; v_updated integer := 0;
begin
  perform public.require_permission('products.import');
  if p_rows is null or jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then
    raise exception 'The list has no rows.' using errcode = 'P0001', hint = 'IMPORT_INVALID';
  end if;
  n := jsonb_array_length(p_rows);
  if n > 500 then raise exception 'Import at most 500 rows at a time.' using errcode = 'P0001', hint = 'IMPORT_INVALID'; end if;

  -- pass 1: validate every row, collect row-level errors, change nothing
  for i in 0..n - 1 loop
    r := p_rows -> i;
    v_code := upper(btrim(coalesce(r ->> 'code', '')));
    v_price_txt := nullif(btrim(coalesce(r ->> 'price', '')), '');
    v_av := lower(nullif(btrim(coalesce(r ->> 'availability', '')), ''));
    v_kind := lower(nullif(btrim(coalesce(r ->> 'discountKind', '')), ''));
    v_val_txt := nullif(btrim(coalesce(r ->> 'discountValue', '')), '');
    select * into pr from public.products where code = v_code and deleted_at is null;
    if v_code = '' then
      e := e || jsonb_build_object('row', i + 2, 'message', 'Product code is missing.');
    elsif v_code = any (seen) then
      e := e || jsonb_build_object('row', i + 2, 'message', 'Code ' || v_code || ' appears more than once in the list.');
    elsif not found then
      e := e || jsonb_build_object('row', i + 2, 'message', 'No product with code ' || v_code || '.');
    else
      v_new_price := pr.price_minor;
      if v_price_txt is not null then
        if v_price_txt !~ '^\d{1,9}(\.\d{1,2})?$' or (v_price_txt::numeric * 100) <= 0 or (v_price_txt::numeric * 100) > 1000000000 then
          e := e || jsonb_build_object('row', i + 2, 'message', 'Price must be a positive amount in taka (e.g. 450 or 450.50).');
        else
          v_new_price := round(v_price_txt::numeric * 100);
        end if;
      end if;
      if v_av is not null and v_av not in ('yes', 'no', 'true', 'false') then
        e := e || jsonb_build_object('row', i + 2, 'message', 'Availability must be yes or no.');
      end if;
      if v_kind is not null and v_kind not in ('percent', 'fixed', 'none') then
        e := e || jsonb_build_object('row', i + 2, 'message', 'Discount kind must be percent, fixed or none.');
      elsif v_kind in ('percent', 'fixed') then
        if v_val_txt is null or v_val_txt !~ '^\d{1,9}(\.\d{1,2})?$' then
          e := e || jsonb_build_object('row', i + 2, 'message', 'Enter a discount value.');
        else
          v_val := case when v_kind = 'percent' then null else round(v_val_txt::numeric * 100)::integer end;
          if v_kind = 'percent' and (v_val_txt !~ '^\d{1,2}$' or v_val_txt::integer not between 1 and 99) then
            e := e || jsonb_build_object('row', i + 2, 'message', 'A percentage discount must be a whole number from 1 to 99.');
          elsif v_kind = 'fixed' and (v_val <= 0 or v_val >= v_new_price) then
            e := e || jsonb_build_object('row', i + 2, 'message', 'A fixed discount must be above 0 and below the price.');
          end if;
        end if;
      elsif v_kind is null and v_val_txt is not null then
        e := e || jsonb_build_object('row', i + 2, 'message', 'Discount value given without a discount kind.');
      elsif v_kind is null and v_price_txt is not null and pr.discount_enabled and pr.discount_kind = 'fixed'
            and pr.discount_value >= v_new_price then
        e := e || jsonb_build_object('row', i + 2, 'message', 'The new price is not above the existing fixed discount; give a discount too.');
      end if;
      if v_price_txt is null and v_av is null and v_kind is null then
        e := e || jsonb_build_object('row', i + 2, 'message', 'Nothing to change on this row.');
      end if;
    end if;
    seen := seen || v_code;
  end loop;
  if jsonb_array_length(e) > 0 then
    return jsonb_build_object('ok', false, 'errors', e, 'updated', 0);
  end if;

  -- pass 2: apply (same transaction; a failure here rolls back everything)
  for i in 0..n - 1 loop
    r := p_rows -> i;
    v_code := upper(btrim(r ->> 'code'));
    v_price_txt := nullif(btrim(coalesce(r ->> 'price', '')), '');
    v_av := lower(nullif(btrim(coalesce(r ->> 'availability', '')), ''));
    v_kind := lower(nullif(btrim(coalesce(r ->> 'discountKind', '')), ''));
    v_val_txt := nullif(btrim(coalesce(r ->> 'discountValue', '')), '');
    update public.products set
        price_minor = coalesce(round(v_price_txt::numeric * 100)::integer, price_minor),
        availability = case when v_av in ('yes', 'true') then true when v_av in ('no', 'false') then false else availability end,
        discount_enabled = case when v_kind in ('percent', 'fixed') then true when v_kind = 'none' then false else discount_enabled end,
        discount_kind = case when v_kind in ('percent', 'fixed') then v_kind when v_kind = 'none' then null else discount_kind end,
        discount_value = case when v_kind = 'percent' then v_val_txt::integer
                              when v_kind = 'fixed' then round(v_val_txt::numeric * 100)::integer
                              when v_kind = 'none' then null else discount_value end
     where code = v_code and deleted_at is null;
    v_updated := v_updated + 1;
  end loop;
  return jsonb_build_object('ok', true, 'errors', '[]'::jsonb, 'updated', v_updated);
end $$;

revoke all on function public.export_range(jsonb) from public, anon, authenticated;
revoke all on function public.admin_export_orders(jsonb), public.admin_export_customers(jsonb),
  public.admin_export_complaints(jsonb), public.admin_import_products(jsonb) from public, anon;
grant execute on function public.admin_export_orders(jsonb), public.admin_export_customers(jsonb),
  public.admin_export_complaints(jsonb), public.admin_import_products(jsonb) to authenticated;
