import 'package:flutter/foundation.dart';

import '../models/voucher.dart';
import '../repositories/repositories.dart';
import 'load_state.dart';

/// Admin-only coupon management: list, create, update, activate/deactivate
/// and delete. Authorization is enforced by the backend; this only holds state.
class VouchersProvider extends ChangeNotifier {
  VouchersProvider(this._repo);

  final VoucherRepository _repo;

  List<Voucher> _vouchers = [];
  LoadState _state = LoadState.idle;
  String? _error;

  List<Voucher> get vouchers => List.unmodifiable(_vouchers);
  LoadState get state => _state;
  String? get error => _error;

  Voucher? byCode(String code) {
    for (final v in _vouchers) {
      if (v.code == code) return v;
    }
    return null;
  }

  Future<void> load() async {
    _state = LoadState.loading;
    _error = null;
    notifyListeners();
    try {
      _vouchers = await _repo.listAll();
      _state = LoadState.ready;
    } catch (e) {
      _error = e.toString();
      _state = LoadState.error;
    }
    notifyListeners();
  }

  /// Throws on failure so the form can show the message.
  Future<Voucher> save(Voucher voucher, {required bool isNew}) async {
    final saved = await _repo.save(voucher, isNew: isNew);
    final next = [for (final v in _vouchers) if (v.code != saved.code) v, saved]
      ..sort((a, b) => a.code.compareTo(b.code));
    _vouchers = next;
    _state = LoadState.ready;
    notifyListeners();
    return saved;
  }

  Future<void> setActive(String code, bool active) async {
    await _repo.setActive(code, active);
    _vouchers = [
      for (final v in _vouchers) v.code == code ? v.copyWith(isActive: active) : v,
    ];
    notifyListeners();
  }

  Future<void> delete(String code) async {
    await _repo.delete(code);
    _vouchers = [for (final v in _vouchers) if (v.code != code) v];
    notifyListeners();
  }

  void reset() {
    _vouchers = [];
    _state = LoadState.idle;
    _error = null;
    notifyListeners();
  }
}
