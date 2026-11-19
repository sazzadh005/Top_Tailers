import '../../core/app_exception.dart';
import '../../domain/discount.dart';
import '../../models/customer_discount.dart';
import '../../models/voucher.dart';
import '../../repositories/repositories.dart';
import 'mock_store.dart';

class MockDiscountRepository implements DiscountRepository {
  MockDiscountRepository(this._store);

  final MockStore _store;

  @override
  Future<CustomerDiscount?> getCustomerDiscount(String customerId) async {
    await _store.wait();
    return _store.customerDiscounts[customerId];
  }

  @override
  Future<List<CustomerDiscount>> listCustomerDiscounts() async {
    await _store.wait();
    return _store.customerDiscounts.values.toList();
  }

  @override
  Future<CustomerDiscount> saveCustomerDiscount(CustomerDiscount discount) async {
    await _store.wait();
    final error = DiscountMath.validateGeneral(discount.kind, discount.value);
    if (error != null) throw AppException(error);
    final saved = CustomerDiscount(
      customerId: discount.customerId,
      kind: discount.kind,
      value: discount.value,
      active: discount.active,
      note: discount.note,
      updatedAt: _store.now(),
    );
    _store.customerDiscounts[discount.customerId] = saved;
    return saved;
  }

  @override
  Future<void> removeCustomerDiscount(String customerId) async {
    await _store.wait();
    _store.customerDiscounts.remove(customerId);
  }
}

class MockVoucherRepository implements VoucherRepository {
  MockVoucherRepository(this._store);

  final MockStore _store;

  @override
  Future<Voucher?> findByCode(String code) async {
    await _store.wait();
    final key = code.trim().toUpperCase();
    for (final v in _store.vouchers) {
      if (v.code == key) return v;
    }
    return null;
  }

  @override
  Future<List<Voucher>> listAll() async {
    await _store.wait();
    final list = [..._store.vouchers]..sort((a, b) => a.code.compareTo(b.code));
    return list;
  }

  @override
  Future<Voucher> save(Voucher voucher, {required bool isNew}) async {
    await _store.wait();
    final code = voucher.code.trim().toUpperCase();
    if (!RegExp(r'^[A-Z0-9_-]{3,24}$').hasMatch(code)) {
      throw AppException('Coupon codes use 3-24 letters, numbers, - or _ only.');
    }
    final error = DiscountMath.validateGeneral(voucher.kind, voucher.value);
    if (error != null) throw AppException(error);
    final index = _store.vouchers.indexWhere((v) => v.code == code);
    if (isNew && index >= 0) {
      throw AppException('A coupon with this code already exists.');
    }
    if (!isNew && index < 0) throw AppException('This coupon no longer exists.');
    final saved = voucher.copyWith(
      title: voucher.title.trim().isEmpty ? code : voucher.title.trim(),
    );
    final normalised = Voucher(
      code: code,
      title: saved.title,
      kind: saved.kind,
      value: saved.value,
      expiresAt: saved.expiresAt,
      categories: saved.categories,
      productIds: saved.productIds,
      customerIds: saved.customerIds,
      isActive: saved.isActive,
      isPublic: saved.isPublic,
    );
    if (index >= 0) {
      _store.vouchers[index] = normalised;
    } else {
      _store.vouchers.add(normalised);
    }
    return normalised;
  }

  @override
  Future<void> setActive(String code, bool active) async {
    await _store.wait();
    final index = _store.vouchers.indexWhere((v) => v.code == code.toUpperCase());
    if (index < 0) throw AppException('This coupon no longer exists.');
    _store.vouchers[index] = _store.vouchers[index].copyWith(isActive: active);
  }

  @override
  Future<void> delete(String code) async {
    await _store.wait();
    _store.vouchers.removeWhere((v) => v.code == code.toUpperCase());
  }
}
