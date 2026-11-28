import '../models/support.dart';

/// Users management (managers & roles), complaints and support chat.
///
/// Only the Supabase backend implements this: these features need real
/// accounts, row-level security and an encrypted message store, so the
/// in-memory demo does not offer them.
abstract class SupportRepository {
  // ---- managers & roles (admin only)
  Future<List<PermissionInfo>> permissions();
  Future<List<ManagerRole>> managerRoles();
  Future<ManagerRole> saveManagerRole({String? id, required String name, String description = '', required List<String> permissions});
  Future<void> deleteManagerRole(String id);
  Future<List<ManagerAccount>> managers();
  Future<ManagerAccount> createManager({
    required String name,
    required String email,
    String phone = '',
    required String password,
    required String roleId,
  });
  Future<ManagerAccount> updateManager(String id, {required String name, required String phone});
  Future<ManagerAccount> setManagerRole(String id, String roleId);
  Future<ManagerAccount> setManagerBlocked(String id, bool blocked, {String reason = ''});
  Future<void> resetManagerPassword(String id, String password);
  Future<void> deleteManager(String id, {String remarks = ''});

  /// Admin data export: kind is orders | customers | complaints. Returns the rows (max 5000) and whether it was cut off.
  Future<({List<Map<String, dynamic>> rows, bool truncated})> exportData(String kind, Map<String, dynamic> filter);
  /// All-or-nothing bulk updates; see [ImportResult].
  Future<ImportResult> importProducts(List<Map<String, String>> rows);
  Future<ImportResult> importManagers(List<Map<String, String>> rows);
  /// Re-creates the sign-in of an archived manager (new password) with the same role.
  Future<ManagerAccount> restoreManager(String deletedId, {required String password, String? roleId, String remarks = ''});
  /// Suspend / reactivate a customer. Needs customers.suspend; the remark is mandatory when suspending.
  Future<void> setCustomerSuspended(String customerId, bool suspended, {String remarks = ''});
  Future<List<DeletedManager>> deletedManagers();

  // ---- complaints
  Future<List<ComplaintCategory>> complaintCategories();
  Future<Complaint> submitComplaint({
    required String categoryId,
    required String subcategoryId,
    required String subject,
    required String description,
    required DateTime incidentAt,
    String? orderId,
    /// Staff only (complaints.create): raise it on behalf of this customer.
    String? customerId,
    List<ComplaintUpload> attachments = const [],
  });
  Future<List<CustomerLookup>> searchCustomers(String query);
  Future<List<Complaint>> myComplaints();
  Future<ComplaintPage> listComplaints({String? status, String? search, int limit = 50, int offset = 0});
  Future<ComplaintDetail> complaint(String id);
  Future<void> addComplaintComment(String id, String body, {bool internal = false, List<ComplaintUpload> attachments = const []});
  Future<void> addComplaintAttachments(String id, List<ComplaintUpload> attachments, {bool internal = false});
  Future<void> resolveComplaint(String id, {required bool close, required String solution});
  Future<void> escalateComplaint(String id, String note);
  Future<void> returnComplaintToManagers(String id, String note);
  Future<SlaSettings> slaSettings();
  Future<SlaSettings> saveSlaSettings({
    String? timezone,
    List<int>? workDays,
    String? dayStart,
    String? dayEnd,
    num? slaHours,
  });
  Future<SlaSettings> addHoliday(String day, String label);
  Future<SlaSettings> removeHoliday(String day);

  /// Uploads a complaint photo/screenshot (background-friendly: returns the Cloudinary asset).
  Future<ComplaintUpload> uploadComplaintImage(String localPath);

  // ---- chat
  Future<ChatSession> startChat();
  Future<ChatSession?> myActiveChat();
  Future<void> chatHeartbeat(String sessionId);
  Future<void> chatDisconnect(String sessionId);
  /// Officer interaction keeps a chat open (the server closes it only when BOTH sides are idle).
  Future<void> chatOfficerHeartbeat(String sessionId);
  Future<List<ChatSession>> chatSessions();
  Future<ChatMessage> sendChatMessage(String sessionId, String body);
  Future<ChatFetch> chatMessages(String sessionId, {DateTime? after});
  Future<void> closeChat(String sessionId);
  Future<List<ChatHistoryEntry>> chatHistory({int limit = 50, int offset = 0});

  /// Admin only: filtered report of closed chats, and its metadata export (up to 5000 rows).
  Future<ChatReportPage> adminChatReport(ChatReportFilter filter, {int limit = 50, int offset = 0});
  Future<ChatReportPage> adminChatExport(ChatReportFilter filter);
  Future<int> adminChatInactivitySeconds();
  Future<int> adminSetChatInactivity(int seconds);

  /// Fires when something may have changed in a chat (realtime ping). The
  /// payload is never trusted: callers re-read through [chatMessages].
  Stream<void> chatPings(String sessionId);
}

/// A complaint attachment already uploaded to Cloudinary.
class ComplaintUpload {
  const ComplaintUpload({required this.url, required this.publicId});

  final String url;
  final String publicId;

  Map<String, String> toJson() => {'url': url, 'publicId': publicId};
}

/// Messages of a chat plus where the chat lives: `active`, or `history` once it
/// was closed and archived.
class ChatFetch {
  const ChatFetch({required this.scope, required this.messages});

  final String scope;
  final List<ChatMessage> messages;

  bool get archived => scope == 'history';
}
