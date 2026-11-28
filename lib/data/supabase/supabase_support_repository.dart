import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/app_exception.dart';
import '../../models/support.dart';
import '../../repositories/support_repository.dart';
import 'cloudinary_uploader.dart';
import 'error_mapper.dart';

/// Users management, complaints and chat on Supabase. Everything goes through
/// the audited SQL functions or the `chat` / `admin-managers` Edge functions;
/// authorisation is decided by the database (and RLS), never by this class.
class SupabaseSupportRepository implements SupportRepository {
  SupabaseSupportRepository(this._client, this._uploader);

  final SupabaseClient _client;
  final CloudinaryUploader _uploader;

  Future<dynamic> _rpc(String fn, [Map<String, dynamic>? params]) async {
    try {
      return await _client.rpc(fn, params: params);
    } catch (e) {
      throw appExceptionFrom(e);
    }
  }

  Future<Map<String, dynamic>> _fn(String name, Map<String, dynamic> body) async {
    try {
      final res = await _client.functions.invoke(name, body: body);
      final d = res.data;
      if (d is Map) return Map<String, dynamic>.from(d);
      throw AppException('The request could not be completed. Please try again.');
    } catch (e) {
      throw appExceptionFrom(e);
    }
  }

  Map<String, dynamic> _map(Object? v) {
    if (v is Map) return Map<String, dynamic>.from(v);
    throw AppException('Unexpected response from the server.');
  }

  List<Map<String, dynamic>> _maps(Object? v) =>
      [for (final e in (v as List? ?? const [])) Map<String, dynamic>.from(e as Map)];

  // ------------------------------------------------------------ managers & roles
  @override
  Future<List<PermissionInfo>> permissions() async =>
      [for (final j in _maps(await _rpc('admin_list_permissions'))) PermissionInfo.fromJson(j)];

  @override
  Future<List<ManagerRole>> managerRoles() async =>
      [for (final j in _maps(await _rpc('admin_list_manager_roles'))) ManagerRole.fromJson(j)];

  @override
  Future<ManagerRole> saveManagerRole({
    String? id,
    required String name,
    String description = '',
    required List<String> permissions,
  }) async {
    final j = await _rpc('admin_save_manager_role', {
      'p': {'id': id, 'name': name.trim(), 'description': description.trim(), 'permissions': permissions},
    });
    return ManagerRole.fromJson(_map(j));
  }

  @override
  Future<void> deleteManagerRole(String id) async {
    await _rpc('admin_delete_manager_role', {'p_id': id});
  }

  @override
  Future<List<ManagerAccount>> managers() async =>
      [for (final j in _maps(await _rpc('admin_list_managers'))) ManagerAccount.fromJson(j)];

  @override
  Future<ManagerAccount> createManager({
    required String name,
    required String email,
    String phone = '',
    required String password,
    required String roleId,
  }) async {
    final d = await _fn('admin-managers', {
      'action': 'create',
      'name': name,
      'email': email,
      'phone': phone,
      'password': password,
      'roleId': roleId,
    });
    return ManagerAccount.fromJson(_map(d['manager']));
  }

  @override
  Future<ManagerAccount> updateManager(String id, {required String name, required String phone}) async =>
      ManagerAccount.fromJson(_map(await _rpc('admin_update_manager', {
        'p_manager': id,
        'p_name': name.trim(),
        'p_phone': phone.trim(),
      })));

  @override
  Future<ManagerAccount> setManagerRole(String id, String roleId) async =>
      ManagerAccount.fromJson(_map(await _rpc('admin_set_manager_role', {'p_manager': id, 'p_role': roleId})));

  @override
  Future<ManagerAccount> setManagerBlocked(String id, bool blocked, {String reason = ''}) async {
    // Goes through the Edge function so the sign-in itself is also disabled / re-enabled.
    final d = await _fn('admin-managers', {
      'action': blocked ? 'block' : 'unblock',
      'managerId': id,
      if (blocked) 'reason': reason,
    });
    return ManagerAccount.fromJson(_map(d['manager']));
  }

  @override
  Future<void> resetManagerPassword(String id, String password) async {
    await _fn('admin-managers', {'action': 'reset_password', 'managerId': id, 'password': password});
  }

  @override
  Future<void> deleteManager(String id, {String remarks = ''}) async {
    await _rpc('admin_delete_manager', {'p_manager': id, 'p_remarks': remarks});
  }

  @override
  Future<ManagerAccount> restoreManager(String deletedId,
      {required String password, String? roleId, String remarks = ''}) async {
    final d = await _fn('admin-managers', {
      'action': 'restore',
      'deletedId': deletedId,
      'password': password,
      if (roleId != null) 'roleId': roleId,
      'remarks': remarks,
    });
    return ManagerAccount.fromJson(_map(d['manager']));
  }

  @override
  Future<({List<Map<String, dynamic>> rows, bool truncated})> exportData(String kind, Map<String, dynamic> filter) async {
    const fn = {'orders': 'admin_export_orders', 'customers': 'admin_export_customers', 'complaints': 'admin_export_complaints'};
    final name = fn[kind];
    if (name == null) throw AppException('Unknown export.');
    final j = _map(await _rpc(name, {'p': filter}));
    return (
      rows: [for (final r in (j['rows'] as List? ?? const [])) _map(r)],
      truncated: j['truncated'] == true,
    );
  }

  @override
  Future<ImportResult> importProducts(List<Map<String, String>> rows) async =>
      ImportResult.fromJson(_map(await _rpc('admin_import_products', {'p_rows': rows})), 'updated');

  @override
  Future<ImportResult> importManagers(List<Map<String, String>> rows) async =>
      ImportResult.fromJson(await _fn('admin-managers', {'action': 'import', 'rows': rows}), 'created');

  @override
  Future<void> setCustomerSuspended(String customerId, bool suspended, {String remarks = ''}) async {
    // Edge function: the database checks customers.suspend, then the sign-in itself is banned / re-enabled.
    await _fn('admin-managers', {
      'action': suspended ? 'suspend_customer' : 'reactivate_customer',
      'customerId': customerId,
      'remarks': remarks,
    });
  }

  @override
  Future<List<DeletedManager>> deletedManagers() async =>
      [for (final j in _maps(await _rpc('admin_list_deleted_managers'))) DeletedManager.fromJson(j)];

  // ------------------------------------------------------------ complaints
  @override
  Future<List<ComplaintCategory>> complaintCategories() async =>
      [for (final j in _maps(await _rpc('complaint_categories_list'))) ComplaintCategory.fromJson(j)];

  @override
  Future<Complaint> submitComplaint({
    required String categoryId,
    required String subcategoryId,
    required String subject,
    required String description,
    required DateTime incidentAt,
    String? orderId,
    String? customerId,
    List<ComplaintUpload> attachments = const [],
  }) async {
    final j = await _rpc(customerId == null ? 'submit_complaint' : 'staff_submit_complaint', {
      'p': {
        'categoryId': categoryId,
        'subcategoryId': subcategoryId,
        'subject': subject.trim(),
        'description': description.trim(),
        'incidentAt': incidentAt.toUtc().toIso8601String(),
        if (orderId != null) 'orderId': orderId,
        if (customerId != null) 'customerId': customerId,
        'attachments': [for (final a in attachments) a.toJson()],
      },
    });
    return Complaint.fromJson(_map(j));
  }

  @override
  Future<List<CustomerLookup>> searchCustomers(String query) async {
    final j = await _rpc('staff_search_customers', {'p_query': query, 'p_limit': 10});
    return [for (final e in (j as List? ?? const [])) CustomerLookup.fromJson(_map(e))];
  }

  @override
  Future<List<Complaint>> myComplaints() async =>
      [for (final j in _maps(await _rpc('my_complaints'))) Complaint.fromJson(j)];

  @override
  Future<ComplaintPage> listComplaints({String? status, String? search, int limit = 50, int offset = 0}) async =>
      ComplaintPage.fromJson(_map(await _rpc('list_complaints', {
        'p_status': status,
        'p_search': (search == null || search.trim().isEmpty) ? null : search.trim(),
        'p_limit': limit,
        'p_offset': offset,
      })));

  @override
  Future<ComplaintDetail> complaint(String id) async =>
      ComplaintDetail.fromJson(_map(await _rpc('get_complaint', {'p_id': id})));

  @override
  Future<void> addComplaintComment(String id, String body,
      {bool internal = false, List<ComplaintUpload> attachments = const []}) async {
    await _rpc('add_complaint_comment', {
      'p_id': id,
      'p_body': body.trim(),
      'p_visibility': internal ? 'internal' : 'external',
      'p_attachments': [for (final a in attachments) a.toJson()],
    });
  }

  @override
  Future<void> addComplaintAttachments(String id, List<ComplaintUpload> attachments, {bool internal = false}) async {
    await _rpc('add_complaint_attachments', {
      'p_id': id,
      'p_attachments': [for (final a in attachments) a.toJson()],
      'p_visibility': internal ? 'internal' : 'external',
    });
  }

  @override
  Future<void> resolveComplaint(String id, {required bool close, required String solution}) async {
    await _rpc('resolve_complaint', {
      'p_id': id,
      'p_status': close ? 'closed' : 'solved',
      'p_solution': solution.trim(),
    });
  }

  @override
  Future<void> escalateComplaint(String id, String note) async {
    await _rpc('escalate_complaint', {'p_id': id, 'p_note': note.trim()});
  }

  @override
  Future<void> returnComplaintToManagers(String id, String note) async {
    await _rpc('admin_return_complaint_to_managers', {'p_id': id, 'p_note': note.trim()});
  }

  @override
  Future<SlaSettings> slaSettings() async => SlaSettings.fromJson(_map(await _rpc('admin_get_sla_settings')));

  @override
  Future<SlaSettings> saveSlaSettings({
    String? timezone,
    List<int>? workDays,
    String? dayStart,
    String? dayEnd,
    num? slaHours,
  }) async =>
      SlaSettings.fromJson(_map(await _rpc('admin_save_sla_settings', {
        'p': {
          if (timezone != null) 'timezone': timezone,
          if (workDays != null) 'workDays': workDays,
          if (dayStart != null) 'dayStart': dayStart,
          if (dayEnd != null) 'dayEnd': dayEnd,
          if (slaHours != null) 'slaHours': slaHours,
        },
      })));

  @override
  Future<SlaSettings> addHoliday(String day, String label) async =>
      SlaSettings.fromJson(_map(await _rpc('admin_add_holiday', {'p_day': day, 'p_label': label.trim()})));

  @override
  Future<SlaSettings> removeHoliday(String day) async =>
      SlaSettings.fromJson(_map(await _rpc('admin_remove_holiday', {'p_day': day})));

  @override
  Future<ComplaintUpload> uploadComplaintImage(String localPath) async {
    final up = await _uploader.uploadComplaintImage(localPath);
    return ComplaintUpload(url: up.url, publicId: up.publicId);
  }

  // ------------------------------------------------------------ chat
  @override
  Future<ChatSession> startChat() async => ChatSession.fromJson(_map(await _rpc('chat_start')));

  @override
  Future<ChatSession?> myActiveChat() async {
    final j = await _rpc('chat_my_active');
    return j == null ? null : ChatSession.fromJson(_map(j));
  }

  @override
  Future<void> chatHeartbeat(String sessionId) async {
    await _rpc('chat_heartbeat', {'p_session': sessionId});
  }

  @override
  Future<void> chatDisconnect(String sessionId) async {
    await _rpc('chat_disconnect', {'p_session': sessionId});
  }

  @override
  Future<void> chatOfficerHeartbeat(String sessionId) async {
    await _rpc('chat_officer_heartbeat', {'p_session': sessionId});
  }

  @override
  Future<ChatReportPage> adminChatReport(ChatReportFilter filter, {int limit = 50, int offset = 0}) async =>
      ChatReportPage.fromJson(_map(await _rpc('admin_chat_report', {'p': filter.toJson(), 'p_limit': limit, 'p_offset': offset})));

  @override
  Future<ChatReportPage> adminChatExport(ChatReportFilter filter) async =>
      ChatReportPage.fromJson(_map(await _rpc('admin_chat_export', {'p': filter.toJson()})));

  @override
  Future<int> adminChatInactivitySeconds() async =>
      (_map(await _rpc('admin_get_chat_settings'))['inactivitySeconds'] as num).toInt();

  @override
  Future<int> adminSetChatInactivity(int seconds) async =>
      (_map(await _rpc('admin_set_chat_inactivity', {'p_seconds': seconds}))['inactivitySeconds'] as num).toInt();

  @override
  Future<List<ChatSession>> chatSessions() async =>
      [for (final j in _maps(await _rpc('chat_list_sessions'))) ChatSession.fromJson(j)];

  @override
  Future<ChatMessage> sendChatMessage(String sessionId, String body) async {
    final d = await _fn('chat', {'action': 'send', 'sessionId': sessionId, 'body': body});
    return ChatMessage.fromJson(_map(d['message']));
  }

  @override
  Future<ChatFetch> chatMessages(String sessionId, {DateTime? after}) async {
    final d = await _fn('chat', {
      'action': 'messages',
      'sessionId': sessionId,
      if (after != null) 'after': after.toUtc().toIso8601String(),
    });
    return ChatFetch(
      scope: (d['scope'] as String?) ?? 'active',
      messages: [for (final j in _maps(d['messages'])) ChatMessage.fromJson(j)],
    );
  }

  @override
  Future<void> closeChat(String sessionId) async {
    await _rpc('chat_close', {'p_session': sessionId});
  }

  @override
  Future<List<ChatHistoryEntry>> chatHistory({int limit = 50, int offset = 0}) async =>
      [for (final j in _maps(await _rpc('chat_history_list', {'p_limit': limit, 'p_offset': offset})))
        ChatHistoryEntry.fromJson(j)];

  @override
  Stream<void> chatPings(String sessionId) {
    late final StreamController<void> controller;
    RealtimeChannel? channel;
    controller = StreamController<void>(
      onListen: () {
        channel = _client
            .channel('support-chat-$sessionId')
            .onPostgresChanges(
              event: PostgresChangeEvent.insert,
              schema: 'public',
              table: 'chat_messages',
              filter: PostgresChangeFilter(
                type: PostgresChangeFilterType.eq,
                column: 'session_id',
                value: sessionId,
              ),
              callback: (_) {
                if (!controller.isClosed) controller.add(null);
              },
            )
            .onPostgresChanges(
              event: PostgresChangeEvent.all,
              schema: 'public',
              table: 'chat_sessions',
              filter: PostgresChangeFilter(
                type: PostgresChangeFilterType.eq,
                column: 'id',
                value: sessionId,
              ),
              callback: (_) {
                if (!controller.isClosed) controller.add(null);
              },
            )
            .subscribe();
      },
      onCancel: () async {
        final c = channel;
        if (c != null) await _client.removeChannel(c);
      },
    );
    return controller.stream;
  }
}
