import 'package:flutter/foundation.dart';

import '../core/app_exception.dart';
import '../models/support.dart';
import '../repositories/support_repository.dart';
import 'load_state.dart';

/// Complaints for both sides: a customer's own list, and the staff queue
/// (admin + managers with `complaints.view`). Visibility is decided by the
/// server; this class only holds what the server returned.
class ComplaintsProvider extends ChangeNotifier {
  ComplaintsProvider(this._repo);

  final SupportRepository? _repo;

  bool get available => _repo != null;

  SupportRepository get repo {
    final r = _repo;
    if (r == null) throw AppException('This feature needs the live backend.');
    return r;
  }

  // ---- categories (customer form)
  List<ComplaintCategory> _categories = [];
  List<ComplaintCategory> get categories => _categories;

  Future<void> loadCategories() async {
    if (_repo == null || _categories.isNotEmpty) return;
    _categories = await repo.complaintCategories();
    notifyListeners();
  }

  // ---- customer
  List<Complaint> _mine = [];
  LoadState _mineState = LoadState.idle;
  String? _mineError;
  List<Complaint> get mine => _mine;
  LoadState get mineState => _mineState;
  String? get mineError => _mineError;

  Future<void> loadMine() async {
    if (_repo == null) return;
    _mineState = LoadState.loading;
    _mineError = null;
    notifyListeners();
    try {
      _mine = await repo.myComplaints();
      _mineState = LoadState.ready;
    } catch (e) {
      _mineError = errorText(e);
      _mineState = LoadState.error;
    }
    notifyListeners();
  }

  Future<Complaint> submit({
    required String categoryId,
    required String subcategoryId,
    required String subject,
    required String description,
    required DateTime incidentAt,
    String? orderId,
    String? customerId,
    List<ComplaintUpload> attachments = const [],
  }) async {
    final c = await repo.submitComplaint(
      categoryId: categoryId,
      subcategoryId: subcategoryId,
      subject: subject,
      description: description,
      incidentAt: incidentAt,
      orderId: orderId,
      customerId: customerId,
      attachments: attachments,
    );
    if (customerId == null) {
      _mine = [c, ..._mine];
      notifyListeners();
    }
    return c;
  }

  // ---- staff queue
  ComplaintPage _page = const ComplaintPage(items: [], counts: {});
  LoadState _queueState = LoadState.idle;
  String? _queueError;
  String? _statusFilter;
  String _search = '';

  List<Complaint> get queue => _page.items;
  Map<String, int> get counts => _page.counts;
  LoadState get queueState => _queueState;
  String? get queueError => _queueError;
  String? get statusFilter => _statusFilter;

  Future<void> loadQueue({String? status, String? search, bool keepFilters = false}) async {
    if (_repo == null) return;
    if (!keepFilters) {
      _statusFilter = status;
      _search = search ?? '';
    }
    _queueState = LoadState.loading;
    _queueError = null;
    notifyListeners();
    try {
      _page = await repo.listComplaints(status: _statusFilter, search: _search);
      _queueState = LoadState.ready;
    } catch (e) {
      _queueError = errorText(e);
      _queueState = LoadState.error;
    }
    notifyListeners();
  }

  Future<void> refreshQueue() => loadQueue(keepFilters: true);

  // ---- SLA settings (admin)
  SlaSettings? _sla;
  SlaSettings? get sla => _sla;

  Future<void> loadSla() async {
    _sla = await repo.slaSettings();
    notifyListeners();
  }

  void setSla(SlaSettings s) {
    _sla = s;
    notifyListeners();
  }

  void reset() {
    _mine = [];
    _page = const ComplaintPage(items: [], counts: {});
    _mineState = LoadState.idle;
    _queueState = LoadState.idle;
    _mineError = null;
    _queueError = null;
    _statusFilter = null;
    _search = '';
    _sla = null;
    notifyListeners();
  }
}
