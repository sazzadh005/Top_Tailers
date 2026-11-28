-- Exports (admin / reports.export) and product bulk update (all-or-nothing, row-level errors).
do $$
declare admin uuid; rahim uuid; mgr1 uuid; mgr2 uuid; j jsonb; k int;
begin
  perform t.seed_people();
  admin := t.person('admin'); rahim := t.person('rahim'); mgr1 := t.person('mgr1'); mgr2 := t.person('mgr2');
  perform t.seed_managers();
  insert into public.products(code, product_name, description, price_minor, category) values
    ('IMP-1', 'Cotton', 'd', 45000, 'Fabrics'), ('IMP-2', 'Silk', 'd', 90000, 'Fabrics'), ('IMP-3', 'Wool', 'd', 120000, 'Fabrics');
  insert into public.orders(id, reference, user_id, customer_name, contact_phone, shipping_address, subtotal_minor, total_minor, order_date)
    values ('00000000-0000-0000-0000-0000000000b1', 'TT-EXP-1', rahim, 'Rahim Uddin', '01712345678', 'Gazipur', 5000, 5000, '2026-11-05 12:00+06'),
           ('00000000-0000-0000-0000-0000000000b2', 'TT-EXP-2', rahim, 'Rahim Uddin', '01712345678', 'Gazipur', 7000, 7000, '2026-11-25 12:00+06');
  insert into public.payments(order_id, method, provider, amount_minor) values ('00000000-0000-0000-0000-0000000000b1', 'cod', 'none', 5000);

  -- access: customers and Chat Support managers refused; Senior Manager and admin allowed
  perform t.as_user(rahim);
  perform t.fails($q$select public.admin_export_orders('{}')$q$, 'permission');
  perform t.fails($q$select public.admin_import_products('[{"code":"IMP-1","price":"10"}]')$q$, 'permission');
  perform t.reset();
  perform t.as_user(mgr2);
  perform t.fails($q$select public.admin_export_customers('{}')$q$, 'permission');
  perform t.fails($q$select public.admin_export_complaints('{}')$q$, 'permission');
  perform t.reset();

  perform t.as_user(admin);
  j := public.admin_export_orders('{}');
  perform t.eq('all orders', (j ->> 'total')::int, 2);
  j := public.admin_export_orders('{"from":"2026-11-01","to":"2026-11-10"}');
  perform t.eq('date range', jsonb_array_length(j -> 'rows'), 1);
  perform t.eq('row content', j -> 'rows' -> 0 ->> 'reference', 'TT-EXP-1');
  perform t.eq('payment joined', j -> 'rows' -> 0 ->> 'paymentMethod', 'cod');
  j := public.admin_export_orders('{"status":"completed"}');
  perform t.eq('status filter', jsonb_array_length(j -> 'rows'), 0);
  perform t.fails($q$select public.admin_export_orders('{"status":"bogus"}')$q$, 'status');
  perform t.fails($q$select public.admin_export_orders('{"from":"2026-12-01","to":"2026-11-01"}')$q$, 'start date');
  perform t.fails($q$select public.admin_export_orders('{"from":"nope"}')$q$, 'valid dates');
  j := public.admin_export_customers('{"search":"rahim"}');
  perform t.eq('customer search', jsonb_array_length(j -> 'rows'), 1);
  perform t.eq('no passwords/ids leaked', (j -> 'rows' -> 0) ? 'id', false);
  perform t.ok('complaints export works', public.admin_export_complaints('{}') ? 'rows');
  perform t.reset();
  perform t.as_user(mgr1);   -- Senior Manager holds reports.export
  perform t.ok('senior manager exports', jsonb_array_length(public.admin_export_orders('{}') -> 'rows') = 2);
  perform t.reset();

  -- product import: row errors => nothing changes
  perform t.as_user(admin);
  j := public.admin_import_products('[
     {"code":"IMP-1","price":"500"},
     {"code":"IMP-2","price":"-5"},
     {"code":"NOPE-9","availability":"yes"},
     {"code":"IMP-3","discountKind":"percent","discountValue":"150"},
     {"code":"IMP-1","price":"1"},
     {"code":"","price":"1"},
     {"code":"IMP-3"}]');
  perform t.eq('not ok', (j ->> 'ok')::boolean, false);
  perform t.eq('every bad row reported', jsonb_array_length(j -> 'errors'), 6);
  perform t.ok('row numbers match the sheet (header = row 1)', j -> 'errors' -> 0 ->> 'row' = '3');
  perform t.eq('nothing applied', (select price_minor from public.products where code = 'IMP-1'), 45000);
  -- valid list applies fully
  j := public.admin_import_products('[
     {"code":"imp-1","price":"500.50","availability":"no"},
     {"code":"IMP-2","discountKind":"percent","discountValue":"10"},
     {"code":"IMP-3","price":"1500","discountKind":"fixed","discountValue":"100"}]');
  perform t.ok('ok', (j ->> 'ok')::boolean and (j ->> 'updated')::int = 3);
  perform t.eq('price in paisa', (select price_minor from public.products where code = 'IMP-1'), 50050);
  perform t.eq('availability', (select availability from public.products where code = 'IMP-1'), false);
  perform t.ok('percent discount', (select discount_enabled and discount_kind = 'percent' and discount_value = 10 from public.products where code = 'IMP-2'));
  perform t.ok('fixed discount in paisa', (select discount_kind = 'fixed' and discount_value = 10000 from public.products where code = 'IMP-3'));
  j := public.admin_import_products('[{"code":"IMP-2","discountKind":"none"}]');
  perform t.ok('discount removed', (select not discount_enabled and discount_kind is null from public.products where code = 'IMP-2'));
  perform t.fails($q$select public.admin_import_products('[]')$q$, 'no rows');
  perform t.fails($q$select public.admin_import_products('{"a":1}')$q$, 'no rows');
  perform t.fails(format('select public.admin_import_products(%L)', (select jsonb_agg(jsonb_build_object('code', 'IMP-1', 'price', '1')) from generate_series(1, 501))), 'at most 500');
  perform t.reset();
  raise notice 'import/export suite OK';
end $$;
