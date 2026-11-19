-- Two payment gateways: AamarPay and SSLCOMMERZ. The customer chooses one when they pay.
--
--  * payment_attempts.gateway records which gateway an attempt belongs to, so the callback
--    verifies with the SAME gateway that started the payment (never one named by a request).
--  * payments.provider may now be 'aamarpay' or 'sslcommerz' for online payments.
--  * start_payment_attempt takes the chosen gateway (default 'aamarpay', so older clients work).
--  * record_payment_result stores the gateway on the payment and keeps its duplicate-reference
--    check per gateway.
-- Idempotent clean-up of the old two-argument function is done with DROP below.

do $$
declare c record;
begin
  for c in select conname from pg_constraint
            where conrelid = 'public.payments'::regclass and contype = 'c'
              and pg_get_constraintdef(oid) ilike '%provider%'
  loop
    execute format('alter table public.payments drop constraint %I', c.conname);
  end loop;
end $$;

alter table public.payments
  add constraint payments_provider_check check (provider in ('none', 'aamarpay', 'sslcommerz')),
  add constraint payments_provider_matches_method check (
    (method = 'cod' and provider = 'none') or (method = 'online' and provider in ('aamarpay', 'sslcommerz')));

alter table public.payment_attempts
  add column if not exists gateway text not null default 'aamarpay'
    check (gateway in ('aamarpay', 'sslcommerz'));

drop function if exists public.start_payment_attempt(uuid, text);

-- Step 1 (called with the CUSTOMER's JWT by the payments-initiate function).
create function public.start_payment_attempt(p_order_id uuid, p_idempotency_key text default null, p_gateway text default 'aamarpay') returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_uid uuid := public.require_user(); o public.orders%rowtype; pm public.payments%rowtype;
  a public.payment_attempts%rowtype; v_profile public.profiles%rowtype;
begin
  if p_gateway is null or p_gateway not in ('aamarpay', 'sslcommerz') then
    raise exception 'Choose a valid payment gateway.' using errcode = 'P0001', hint = 'GATEWAY_INVALID';
  end if;
  perform public.check_rate_limit('pay-start', 10);
  select * into o from public.orders where id = p_order_id for update;
  if not found or o.user_id <> v_uid then
    raise exception 'Order not found.' using errcode = 'P0001', hint = 'ORDER_NOT_FOUND';
  end if;
  select * into pm from public.payments where order_id = o.id for update;
  if pm.method <> 'online' then
    raise exception 'This order is Cash on Delivery.' using errcode = 'P0001', hint = 'PAYMENT_NOT_ONLINE';
  end if;
  if o.status = 'cancelled' then
    raise exception 'This order was cancelled.' using errcode = 'P0001', hint = 'ORDER_CANCELLED';
  end if;
  if pm.status = 'successful' then
    raise exception 'This order is already paid.' using errcode = 'P0001', hint = 'PAYMENT_ALREADY_PAID';
  end if;
  if o.total_minor <= 0 then
    raise exception 'Nothing to pay for this order.' using errcode = 'P0001';
  end if;

  if p_idempotency_key is not null then
    select * into a from public.payment_attempts where order_id = o.id and idempotency_key = p_idempotency_key;
  end if;
  if a.id is not null and a.gateway <> p_gateway then
    raise exception 'The payment method changed. Please start the payment again.' using errcode = 'P0001', hint = 'GATEWAY_CHANGED';
  end if;
  if not found or a.id is null then
    insert into public.payment_attempts(order_id, tran_id, amount_minor, currency, idempotency_key, gateway)
    values (o.id, 'TTF' || substr(replace(gen_random_uuid()::text, '-', ''), 1, 24), o.total_minor,
            coalesce((select value from public.app_settings where key = 'aamarpay_currency'), 'BDT'), p_idempotency_key, p_gateway)
    returning * into a;
  end if;
  -- The payment shows the gateway the customer picked (it stays pending until verified).
  update public.payments set provider = p_gateway where id = pm.id;
  select * into v_profile from public.profiles where id = v_uid;
  return jsonb_build_object(
    'tranId', a.tran_id, 'amountMinor', a.amount_minor,
    'amountDecimal', (a.amount_minor / 100)::text || '.' || lpad((a.amount_minor % 100)::text, 2, '0'),
    'currency', a.currency, 'orderId', o.id, 'orderReference', o.reference,
    'customerName', v_profile.name, 'customerEmail', v_profile.email, 'customerPhone', o.contact_phone,
    'customerAddress', o.shipping_address,
    'description', 'Order ' || o.reference, 'paymentUrl', a.payment_url, 'status', a.status, 'gateway', a.gateway);
end $$;

create or replace function public.payment_attempt_info(p_tran_id text) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('tranId', a.tran_id, 'orderId', a.order_id, 'amountMinor', a.amount_minor,
                            'currency', a.currency, 'status', a.status, 'gateway', a.gateway)
    from public.payment_attempts a where a.tran_id = p_tran_id
$$;

-- Applies a VERIFIED gateway result (service role ONLY); see the earlier definition for the rules.
create or replace function public.record_payment_result(p_tran_id text, p_verified jsonb, p_expected_store text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  a public.payment_attempts%rowtype; pm public.payments%rowtype; o public.orders%rowtype;
  v_code text := coalesce(p_verified ->> 'statusCode', '');
  v_amount_text text := p_verified ->> 'amount'; v_amount bigint;
  v_cur text := nullif(btrim(coalesce(p_verified ->> 'currency', '')), '');
  v_mer text := p_verified ->> 'merTxnId'; v_pg text := nullif(btrim(coalesce(p_verified ->> 'pgTxnId', '')), '');
  v_store text := nullif(btrim(coalesce(p_verified ->> 'storeId', '')), '');
  v_safe jsonb; v_problem text;
begin
  select * into a from public.payment_attempts where tran_id = p_tran_id for update;
  if not found then
    raise exception 'Unknown transaction.' using errcode = 'P0001', hint = 'PAYMENT_UNKNOWN';
  end if;
  select * into pm from public.payments where order_id = a.order_id for update;
  select * into o from public.orders where id = a.order_id;

  v_safe := jsonb_strip_nulls(jsonb_build_object(
    'statusCode', v_code, 'payStatus', p_verified ->> 'payStatus', 'merTxnId', v_mer, 'pgTxnId', v_pg,
    'amount', v_amount_text, 'currency', v_cur, 'storeId', v_store, 'paymentType', p_verified ->> 'paymentType'));

  if a.status = 'successful' then
    return jsonb_build_object('outcome', 'already_processed', 'orderId', o.id);   -- repeated callback
  end if;

  if v_amount_text ~ '^[0-9]+(\.[0-9]{1,2})?$' then
    v_amount := split_part(v_amount_text, '.', 1)::bigint * 100
                + coalesce(nullif(rpad(split_part(v_amount_text, '.', 2), 2, '0'), '')::bigint, 0);
  end if;

  if v_code = '2' then
    if v_mer is distinct from a.tran_id then v_problem := 'Transaction id does not match.';
    elsif v_amount is null or v_amount <> a.amount_minor then v_problem := 'Amount does not match the order.';
    elsif v_cur is not null and upper(v_cur) <> upper(a.currency) then v_problem := 'Currency does not match.';
    elsif p_expected_store is not null and v_store is not null and v_store <> p_expected_store then v_problem := 'Store does not match.';
    elsif v_pg is not null and exists (select 1 from public.payments x where x.provider = a.gateway
            and x.transaction_ref = v_pg and x.order_id <> a.order_id) then v_problem := 'Gateway transaction already used by another order.';
    end if;
    if v_problem is not null then
      update public.payment_attempts set status = 'mismatch', verification = v_safe, gateway_txn_id = v_pg, updated_at = now() where id = a.id;
      update public.payments set needs_review = true, review_reason = v_problem where id = pm.id;
      perform public.release_order_draft(o.id);   -- the shop must be able to see an order it may have been paid for
      return jsonb_build_object('outcome', 'mismatch', 'reason', v_problem, 'orderId', o.id);
    end if;

    update public.payment_attempts set status = 'successful', verification = v_safe, gateway_txn_id = v_pg, updated_at = now() where id = a.id;
    if pm.status = 'successful' then
      update public.payments set needs_review = true, review_reason = 'A second successful payment was received for this order.' where id = pm.id;
      return jsonb_build_object('outcome', 'duplicate_success', 'orderId', o.id);
    end if;
    update public.payments set status = 'successful', provider = a.gateway, transaction_ref = v_pg where id = pm.id;
    if o.status = 'cancelled' then
      update public.payments set needs_review = true, review_reason = 'Payment received for a cancelled order; the refund is due to the customer.' where id = pm.id;
    end if;
    if o.awaiting_payment then
      -- Verified payment: only now does the order really exist for the customer and the shop.
      perform public.release_order_draft(o.id);
      perform public.notify(o.user_id, 'Order placed',
        'Your order ' || o.reference || ' was received and paid online. It is waiting for confirmation.');
    end if;
    perform public.notify(o.user_id, 'Payment received', 'We received your online payment for order ' || o.reference || '.');
    return jsonb_build_object('outcome', 'paid', 'orderId', o.id);

  elsif v_code = '7' or v_code = '3' then
    update public.payment_attempts set status = case when v_code = '3' then 'expired' else 'failed' end,
           verification = v_safe, updated_at = now() where id = a.id;
    if pm.status in ('pending', 'cancelled') then
      update public.payments set status = 'failed' where id = pm.id;
      perform public.notify(o.user_id, 'Payment not completed',
        case when o.awaiting_payment
             then 'Your online payment did not complete, so no order was placed. Your cart is unchanged.'
             else 'The online payment for order ' || o.reference || ' did not complete. You can try again from the order page.' end);
    end if;
    return jsonb_build_object('outcome', case when v_code = '3' then 'expired' else 'failed' end, 'orderId', o.id);
  end if;

  update public.payment_attempts set verification = v_safe, updated_at = now() where id = a.id;
  return jsonb_build_object('outcome', 'pending', 'orderId', o.id);   -- still initiated at the gateway
end $$;

revoke execute on function public.start_payment_attempt(uuid, text, text) from public, anon;
grant execute on function public.start_payment_attempt(uuid, text, text) to authenticated;
