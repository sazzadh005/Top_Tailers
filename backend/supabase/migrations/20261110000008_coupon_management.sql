-- Coupon management for the Shop Admin.
--
--  1. Coupons can be limited to specific PRODUCTS and/or specific CUSTOMERS.
--  2. The server enforces both limits when a customer applies a coupon and again
--     when the order is placed (place_order calls compute_pricing).
--  3. Admin functions: save (create/update), activate/deactivate, delete, list.
--  4. A coupon limited to chosen customers is never advertised as a public offer,
--     and customers never receive the list of other customers' ids.

alter table public.vouchers
  add column if not exists product_ids uuid[] not null default '{}',
  add column if not exists customer_ids uuid[] not null default '{}';

alter table public.vouchers
  add constraint vouchers_public_unrestricted check (cardinality(customer_ids) = 0 or not is_public);

create or replace function public.voucher_json(v public.vouchers) returns jsonb language sql stable as $$
  select jsonb_build_object('code', v.code, 'title', v.title, 'kind', v.kind, 'value', v.value,
    'expiresAt', v.expires_at, 'categories', to_jsonb(v.categories),
    'productIds', to_jsonb(v.product_ids), 'customerIds', to_jsonb(v.customer_ids),
    'isActive', v.is_active, 'isPublic', v.is_public)
$$;

-- Customer-facing lookup: refuses a coupon that is reserved for other customers
-- and, for an allowed customer, returns only their own id in customerIds.
create or replace function public.get_voucher(p_code text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v public.vouchers%rowtype;
begin
  if auth.uid() is null then
    raise exception 'Please sign in.' using errcode = '28000', hint = 'UNAUTHENTICATED';
  end if;
  perform public.check_rate_limit('voucher', 30);
  select * into v from public.vouchers where code = upper(btrim(coalesce(p_code, '')));
  if not found then return null; end if;
  if cardinality(v.customer_ids) > 0 then
    if not (auth.uid() = any (v.customer_ids)) then
      raise exception 'This voucher is not available for your account.' using errcode = 'P0001', hint = 'VOUCHER_INVALID';
    end if;
    return public.voucher_json(v) || jsonb_build_object('customerIds', jsonb_build_array(auth.uid()));
  end if;
  return public.voucher_json(v);
end $$;

create or replace function public.compute_pricing(p_lines jsonb, p_voucher text, p_customer uuid, p_now timestamptz default now())
returns jsonb language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_count integer; v_resolved integer;
  v_subtotal bigint; v_after bigint; v_base_all bigint; v_base_voucher bigint;
  v_code text := upper(btrim(coalesce(p_voucher, '')));
  v_vou public.vouchers%rowtype; v_has_vou boolean := false;
  v_cust public.customer_discounts%rowtype; v_has_cust boolean := false;
  v_vou_amt bigint := 0; v_cust_amt bigint := 0; v_note text; v_issue text;
  v_source text := 'none'; v_applied_vou bigint := 0; v_applied_cust bigint := 0;
  v_flat bigint; v_free bigint; v_delivery bigint; v_cats text[]; v_pids uuid[]; v_scope text;
begin
  if p_lines is null or jsonb_typeof(p_lines) <> 'array' then
    raise exception 'Your cart is empty.' using errcode = 'P0001', hint = 'CART_EMPTY';
  end if;
  v_count := jsonb_array_length(p_lines);

  if v_code <> '' then
    select * into v_vou from public.vouchers where code = v_code;
    v_has_vou := found;
  end if;
  v_cats := case when v_has_vou then v_vou.categories else '{}'::text[] end;
  v_pids := case when v_has_vou then v_vou.product_ids else '{}'::uuid[] end;

  select count(*),
         coalesce(sum(p.price_minor::bigint * s.qty), 0),
         coalesce(sum((p.price_minor - public.product_discount_minor(p))::bigint * s.qty), 0),
         coalesce(sum(p.price_minor::bigint * s.qty) filter (where public.product_discount_minor(p) = 0), 0),
         coalesce(sum(p.price_minor::bigint * s.qty) filter (where public.product_discount_minor(p) = 0
                   and (cardinality(v_cats) = 0 or p.category = any (v_cats))
                   and (cardinality(v_pids) = 0 or p.id = any (v_pids))), 0)
    into v_resolved, v_subtotal, v_after, v_base_all, v_base_voucher
  from (select (l ->> 'productId')::uuid as pid, (l ->> 'quantity')::integer as qty
          from jsonb_array_elements(p_lines) l) s
  join public.products p on p.id = s.pid and p.deleted_at is null;

  if v_resolved <> v_count then
    raise exception 'An item in your cart is no longer available. Please update your cart.'
      using errcode = 'P0001', hint = 'PRODUCT_UNAVAILABLE';
  end if;

  if p_customer is not null then
    select * into v_cust from public.customer_discounts where customer_id = p_customer and active;
    v_has_cust := found;
    if v_has_cust then v_cust_amt := public.discount_amount(v_cust.kind, v_cust.value, v_base_all); end if;
  end if;

  if v_code <> '' then
    if not v_has_vou then
      v_issue := 'notFound'; v_note := 'This voucher code is not valid.';
    elsif not v_vou.is_active then
      v_issue := 'inactive'; v_note := 'This voucher is not active.';
    elsif v_vou.expires_at is not null and p_now >= v_vou.expires_at then
      v_issue := 'expired'; v_note := 'This voucher has expired.';
    elsif cardinality(v_vou.customer_ids) > 0
          and (p_customer is null or not (p_customer = any (v_vou.customer_ids))) then
      v_issue := 'notEligible'; v_note := 'This voucher is not available for your account.';
    elsif v_count = 0 then
      v_issue := 'emptyCart'; v_note := 'Add items to your cart before applying a voucher.';
    elsif v_base_voucher <= 0 then
      v_issue := 'notApplicable';
      v_scope := case when cardinality(v_vou.product_ids) > 0 then ' for this voucher'
                      when cardinality(v_vou.categories) = 0 then ''
                      else ' in ' || array_to_string(v_vou.categories, ', ') end;
      v_note := 'No eligible items' || v_scope || '. Vouchers do not apply to items that already have a discount.';
    else
      v_vou_amt := public.discount_amount(v_vou.kind, v_vou.value, v_base_voucher);
    end if;
  end if;

  if v_vou_amt > v_cust_amt then
    v_source := 'voucher'; v_applied_vou := v_vou_amt;
  elsif v_cust_amt > 0 then
    v_source := 'customer'; v_applied_cust := v_cust_amt;
    if v_has_vou and v_issue is null then
      v_note := 'Voucher ' || v_vou.code || ' not applied: your customer discount is larger. Only one order-level discount can apply.';
    end if;
  end if;

  v_flat := coalesce(public.get_setting_bigint('delivery_flat_minor'), 0);
  v_free := public.get_setting_bigint('delivery_free_above_minor');
  v_delivery := case when v_free is not null and v_after >= v_free then 0 else v_flat end;

  return jsonb_build_object(
    'subtotalMinor', v_subtotal,
    'productDiscountMinor', v_subtotal - v_after,
    'customerDiscountMinor', v_applied_cust,
    'voucherDiscountMinor', v_applied_vou,
    'deliveryMinor', v_delivery,
    'totalMinor', greatest(0, v_subtotal - (v_subtotal - v_after) - v_applied_cust - v_applied_vou + v_delivery),
    'voucherCode', case when v_source = 'voucher' then v_vou.code end,
    'source', v_source,
    'voucherNote', v_note,
    'voucherIssue', v_issue
  );
end $$;

create or replace function public.admin_save_voucher(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_code text := upper(btrim(coalesce(p ->> 'code', ''))); v_kind text := p ->> 'kind';
  v_val integer := nullif(p ->> 'value', '')::integer; v_cats text[]; v public.vouchers%rowtype;
  v_pids uuid[]; v_cids uuid[]; v_new boolean := coalesce((p ->> 'isNew')::boolean, false);
  v_exists boolean;
begin
  perform public.require_admin();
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

-- Placed orders keep their recorded voucher code (plain text), so deleting a
-- coupon never changes order history. Banners that pointed at it are detached.
create or replace function public.admin_delete_voucher(p_code text) returns void
language plpgsql security definer set search_path = public as $$
declare v_code text := upper(btrim(coalesce(p_code, '')));
begin
  perform public.require_admin();
  update public.promo_banners set voucher_code = null where voucher_code = v_code;
  delete from public.vouchers where code = v_code;
end $$;

revoke execute on function public.admin_delete_voucher(text) from public, anon;
grant execute on function public.admin_delete_voucher(text) to authenticated;
