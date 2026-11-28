import 'package:flutter/foundation.dart';

import '../core/app_exception.dart';
import '../models/support.dart';
import '../repositories/support_repository.dart';
import 'load_state.dart';

/// Admin-only: Shop Managers, their roles/permissions and the deleted-managers
/// archive. The server re-checks that the caller is the admin on every call.
class ManagersProvider extends ChangeNotifier {
  ManagersProvider(this._repo);

  final SupportRepository? _repo;

  bool get available => _repo != null;

  List<ManagerAccount> _managers = [];
  List<ManagerRole> _roles = [];
  List<PermissionInfo> _permissions = [];
  List<DeletedManager> _deleted = [];
  LoadState _state = LoadState.idle;
  LoadState _deletedState = LoadState.idle;
  String? _error;
  String? _deletedError;

  List<ManagerAccount> get managers => _managers;
  List<ManagerRole> get roles => _roles;
  List<PermissionInfo> get permissions => _permissions;
  List<DeletedManager> get deletedManagers => _deleted;
  LoadState get state => _state;
  LoadState get deletedState => _deletedState;
  String? get error => _error;
  String? get deletedError => _deletedError;

  SupportRepository get _r {
    final r = _repo;
    if (r == null) throw AppException('This feature needs the live backend.');
    return r;
  }

  Future<void> load() async {
    if (_repo == null) return;
    _state = LoadState.loading;
    _error = null;
    notifyListeners();
    try {
      final results = await Future.wait([_r.managers(), _r.managerRoles(), _r.permissions()]);
      _managers = results[0] as List<ManagerAccount>;
      _roles = results[1] as List<ManagerRole>;
      _permissions = results[2] as List<PermissionInfo>;
      _state = LoadState.ready;
    } catch (e) {
      _error = errorText(e);
      _state = LoadState.error;
    }
    notifyListeners();
  }

  Future<void> loadDeleted() async {
    if (_repo == null) return;
    _deletedState = LoadState.loading;
    _deletedError = null;
    notifyListeners();
    try {
      _deleted = await _r.deletedManagers();
      _deletedState = LoadState.ready;
    } catch (e) {
      _deletedError = errorText(e);
      _deletedState = LoadState.error;
    }
    notifyListeners();
  }

  void _replace(ManagerAccount m) {
    final i = _managers.indexWhere((x) => x.id == m.id);
    _managers = [..._managers];
    if (i >= 0) {
      _managers[i] = m;
    } else {
      _managers.insert(0, m);
    }
    notifyListeners();
  }

  Future<void> create({
    required String name,
    required String email,
    String phone = '',
    required String password,
    required String roleId,
  }) async {
    final m = await _r.createManager(name: name, email: email, phone: phone, password: password, roleId: roleId);
    _replace(m);
    await _reloadRoles();
  }

  Future<void> update(String id, {required String name, required String phone}) async =>
      _replace(await _r.updateManager(id, name: name, phone: phone));

  Future<void> setRole(String id, String roleId) async {
    _replace(await _r.setManagerRole(id, roleId));
    await _reloadRoles();
  }

  Future<void> setBlocked(String id, bool blocked, {String reason = ''}) async =>
      _replace(await _r.setManagerBlocked(id, blocked, reason: reason));

  Future<void> resetPassword(String id, String password) => _r.resetManagerPassword(id, password);

  Future<void> restoreDeleted(String deletedId, {required String password, String? roleId, String remarks = ''}) async {
    final m = await _r.restoreManager(deletedId, password: password, roleId: roleId, remarks: remarks);
    _replace(m);
    await Future.wait([loadDeleted(), _reloadRoles()]);
  }

  Future<void> delete(String id, {String remarks = ''}) async {
    await _r.deleteManager(id, remarks: remarks);
    _managers = [for (final m in _managers) if (m.id != id) m];
    notifyListeners();
    await _reloadRoles();
  }

  Future<void> saveRole({String? id, required String name, String description = '', required List<String> permissions}) async {
    await _r.saveManagerRole(id: id, name: name, description: description, permissions: permissions);
    // Role changes alter what managers may do: refresh both lists from the server.
    await load();
  }

  Future<void> deleteRole(String id) async {
    await _r.deleteManagerRole(id);
    await load();
  }

  Future<void> _reloadRoles() async {
    try {
      _roles = await _r.managerRoles();
      notifyListeners();
    } catch (_) {
      // counts only; the next refresh corrects them
    }
  }

  void reset() {
    _managers = [];
    _roles = [];
    _permissions = [];
    _deleted = [];
    _state = LoadState.idle;
    _deletedState = LoadState.idle;
    _error = null;
    _deletedError = null;
    notifyListeners();
  }
}
