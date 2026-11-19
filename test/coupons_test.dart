import 'package:flutter_test/flutter_test.dart';
import 'package:top_tailers_/core/app_exception.dart';
import 'package:top_tailers_/domain/discount.dart';
import 'package:top_tailers_/domain/pricing.dart';
import 'package:top_tailers_/models/voucher.dart';
import 'package:top_tailers_/providers/cart_provider.dart';
import 'package:top_tailers_/providers/vouchers_provider.dart';

import 'support.dart';

PricedLine line(String id, int price, {int qty = 1, int? unit}) => PricedLine(
      productId: id,
      category: 'Fabrics',
      listUnitMinor: price,
      unitMinor: unit ?? price,
      quantity: qty,
    );

Voucher coupon({
  String code = 'NEW10',
  Set<String> products = const {},
  Set<String> customers = const {},
  Set<String> categories = const {},
  bool active = true,
  DateTime? expires,
}) =>
    Voucher(
      code: code,
      title: 'Test',
      kind: DiscountKind.percent,
      value: 10,
      productIds: products,
      customerIds: customers,
      categories: categories,
      isActive: active,
      expiresAt: expires,
    );

void main() {
  group('coupon rules: products and customers', () {
    final lines = [line('a', 10000), line('b', 20000)];

    test('a product-limited coupon discounts only the selected products', () {
      final r = VoucherRules.evaluate(coupon(products: {'a'}), lines, now: kNow);
      expect(r.isValid, isTrue);
      expect(r.discountMinor, 1000);
    });

    test('a product-limited coupon is not applicable when none are in the cart', () {
      final r = VoucherRules.evaluate(coupon(products: {'zzz'}), lines, now: kNow);
      expect(r.issue, VoucherIssue.notApplicable);
    });

    test('products with their own discount are never discounted again', () {
      final r = VoucherRules.evaluate(
        coupon(products: {'a'}),
        [line('a', 10000, unit: 9000), line('b', 20000)],
        now: kNow,
      );
      expect(r.issue, VoucherIssue.notApplicable);
    });

    test('a customer-limited coupon works only for the chosen customers', () {
      final v = coupon(customers: {'u2'});
      expect(VoucherRules.evaluate(v, lines, now: kNow, customerId: 'u2').isValid, isTrue);
      expect(VoucherRules.evaluate(v, lines, now: kNow, customerId: 'u3').issue,
          VoucherIssue.notEligible);
      expect(VoucherRules.evaluate(v, lines, now: kNow).issue, VoucherIssue.notEligible);
    });

    test('an unrestricted coupon is open to every customer', () {
      expect(VoucherRules.evaluate(coupon(), lines, now: kNow, customerId: 'anyone').isValid, isTrue);
      expect(VoucherRules.evaluate(coupon(), lines, now: kNow).isValid, isTrue);
    });

    test('inactive and expired still win over eligibility', () {
      expect(VoucherRules.evaluate(coupon(active: false), lines, now: kNow).issue,
          VoucherIssue.inactive);
      expect(
        VoucherRules.evaluate(coupon(expires: kNow), lines, now: kNow).issue,
        VoucherIssue.expired,
      );
    });
  });

  group('VouchersProvider (admin coupon management)', () {
    test('create, duplicate, update, status change and delete', () async {
      final s = testServices();
      final p = VouchersProvider(s.vouchers);
      await p.load();
      final before = p.vouchers.length;
      expect(before, greaterThanOrEqualTo(5));

      final created = await p.save(coupon(code: 'EID20', products: {'p14'}, customers: {'u2'}), isNew: true);
      expect(created.code, 'EID20');
      expect(p.vouchers.length, before + 1);
      expect(p.byCode('EID20')!.customerIds, {'u2'});
      final codes = p.vouchers.map((v) => v.code).toList();
      expect(codes, [...codes]..sort(), reason: 'list stays sorted');

      expect(
        () => p.save(coupon(code: 'EID20'), isNew: true),
        throwsA(isA<AppException>().having((e) => e.message, 'message', contains('already exists'))),
      );

      await p.save(coupon(code: 'EID20', products: {'p14'}).copyWith(value: 25), isNew: false);
      expect(p.byCode('EID20')!.value, 25);
      expect(p.byCode('EID20')!.customerIds, isEmpty, reason: 'edit replaces the conditions');

      await p.setActive('EID20', false);
      expect(p.byCode('EID20')!.isActive, isFalse);
      expect((await s.vouchers.findByCode('eid20'))!.isActive, isFalse);

      await p.delete('EID20');
      expect(p.byCode('EID20'), isNull);
      expect(await s.vouchers.findByCode('EID20'), isNull);
    });

    test('invalid codes and values are rejected', () async {
      final s = testServices();
      final p = VouchersProvider(s.vouchers);
      expect(() => p.save(coupon(code: 'A'), isNew: true), throwsA(isA<AppException>()));
      expect(() => p.save(coupon(code: 'BAD CODE'), isNew: true), throwsA(isA<AppException>()));
      expect(
        () => p.save(coupon(code: 'BIG').copyWith(value: 100), isNew: true),
        throwsA(isA<AppException>()),
      );
      expect(() => p.save(coupon(code: 'GHOST'), isNew: false), throwsA(isA<AppException>()));
    });
  });

  group('coupon at checkout', () {
    test('a customer-limited coupon applies for that customer only', () async {
      final s = testServices();
      await VouchersProvider(s.vouchers).save(coupon(code: 'VIPONLY', customers: {'u2'}), isNew: true);
      final product = (await s.catalog.getProduct('p14'))!;

      final rahim = CartProvider(s.vouchers, s.discounts, clock: () => kNow);
      await rahim.attachCustomer('u2');
      rahim.add(product, quantity: 2);
      expect((await rahim.applyVoucher('viponly')).ok, isTrue);
      expect(rahim.breakdown.voucherDiscountMinor, 5000);

      final other = CartProvider(s.vouchers, s.discounts, clock: () => kNow);
      await other.attachCustomer('u3');
      other.add(product, quantity: 2);
      final r = await other.applyVoucher('VIPONLY');
      expect(r.ok, isFalse);
      expect(r.message, contains('not available'));
      expect(other.breakdown.voucherDiscountMinor, 0);
    });

    test('a product-limited coupon ignores other products in the cart', () async {
      final s = testServices();
      await VouchersProvider(s.vouchers).save(coupon(code: 'ONLYP14', products: {'p14'}), isNew: true);
      final cart = CartProvider(s.vouchers, s.discounts, clock: () => kNow);
      await cart.attachCustomer('u2');
      cart.add((await s.catalog.getProduct('p14'))!, quantity: 2);
      expect((await cart.applyVoucher('ONLYP14')).ok, isTrue);
      expect(cart.breakdown.voucherDiscountMinor, 5000);
    });

    test('customer-limited coupons are not advertised as public offers', () async {
      final s = testServices();
      await VouchersProvider(s.vouchers)
          .save(coupon(code: 'SECRETVIP', customers: {'u2'}).copyWith(isPublic: true), isNew: true);
      final home = await s.catalog.getHome();
      expect(home.offers.any((o) => o.code == 'SECRETVIP'), isFalse);
    });
  });
}
