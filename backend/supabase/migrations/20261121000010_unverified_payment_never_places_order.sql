-- An online payment that cannot be verified (amount, currency, store or transaction id does not
-- match, or the amount is missing) must never place an order. Before this migration such a result
-- released the hidden draft, so the shop and the customer saw a placed order for a payment the
-- server could not confirm. Now the draft stays hidden, the attempt is marked 'mismatch', the payment
-- is flagged for review and the customer is told no order was placed. Only a verified successful
-- payment (status code 2 with matching transaction id, amount, currency and store) releases a draft,
-- exactly once.
--
-- Only record_payment_result changes; its signature, grants and every other branch are as before.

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
      -- An unverifiable payment NEVER places an order: the draft stays hidden. The attempt (status
      -- 'mismatch', with the gateway's answer in `verification`) and the needs_review flag are the
      -- record the shop uses to reconcile a customer who says they were charged.
      if o.awaiting_payment then
        perform public.notify(o.user_id, 'Payment could not be verified',
          'We could not verify your online payment, so no order was placed. If money left your account, '
          || 'please contact the shop and quote payment reference ' || a.tran_id || '.');
      end if;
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

revoke execute on function public.record_payment_result(text, jsonb, text) from public, anon, authenticated;
grant execute on function public.record_payment_result(text, jsonb, text) to service_role;
