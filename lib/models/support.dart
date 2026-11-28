/// Models for Users (managers & roles), Complaints and Support chat.
/// They mirror the JSON returned by the SQL functions / Edge functions.
library;

typedef Json = Map<String, dynamic>;

DateTime _dt(Object? v) => DateTime.parse(v as String).toLocal();
DateTime? _dtn(Object? v) => v == null ? null : _dt(v);
int _int(Object? v) => v is num ? v.toInt() : int.parse('$v');
List<Json> _list(Object? v) => [for (final e in (v as List? ?? const [])) Map<String, dynamic>.from(e as Map)];

// ------------------------------------------------------------------ permissions
/// Permission keys (see `permissions` table in the backend).
class Perm {
  Perm._();
  static const complaintsView = 'complaints.view';
  static const complaintsAct = 'complaints.act';
  static const complaintsInternal = 'complaints.internal';
  static const chatSupport = 'chat.support';
  static const chatHistory = 'chat.history';
  static const complaintsCreate = 'complaints.create';
}

class PermissionInfo {
  const PermissionInfo({required this.key, required this.label, required this.description});

  final String key;
  final String label;
  final String description;

  factory PermissionInfo.fromJson(Json j) => PermissionInfo(
        key: j['key'] as String,
        label: (j['label'] as String?) ?? (j['key'] as String),
        description: (j['description'] as String?) ?? '',
      );
}

class ManagerRole {
  const ManagerRole({
    required this.id,
    required this.name,
    required this.description,
    required this.permissions,
    required this.isSystem,
    required this.managerCount,
  });

  final String id;
  final String name;
  final String description;
  final List<String> permissions;
  final bool isSystem;
  final int managerCount;

  factory ManagerRole.fromJson(Json j) => ManagerRole(
        id: j['id'] as String,
        name: j['name'] as String,
        description: (j['description'] as String?) ?? '',
        permissions: [for (final p in (j['permissions'] as List? ?? const [])) p as String],
        isSystem: j['isSystem'] == true,
        managerCount: _int(j['managerCount'] ?? 0),
      );
}

class ManagerAccount {
  const ManagerAccount({
    required this.id,
    required this.name,
    required this.email,
    required this.phone,
    required this.blocked,
    this.blockedReason,
    this.blockedAt,
    this.roleId,
    this.roleName,
    required this.permissions,
    required this.createdAt,
  });

  final String id;
  final String name;
  final String email;
  final String phone;
  final bool blocked;
  final String? blockedReason;
  final DateTime? blockedAt;
  final String? roleId;
  final String? roleName;
  final List<String> permissions;
  final DateTime createdAt;

  factory ManagerAccount.fromJson(Json j) => ManagerAccount(
        id: j['id'] as String,
        name: j['name'] as String,
        email: j['email'] as String,
        phone: (j['phone'] as String?) ?? '',
        blocked: j['blocked'] == true,
        blockedReason: j['blockedReason'] as String?,
        blockedAt: _dtn(j['blockedAt']),
        roleId: j['roleId'] as String?,
        roleName: j['roleName'] as String?,
        permissions: [for (final p in (j['permissions'] as List? ?? const [])) p as String],
        createdAt: _dt(j['createdAt']),
      );
}

/// Archive entry for a manager the admin deleted.
class DeletedManager {
  const DeletedManager({
    required this.id,
    required this.originalUserId,
    required this.name,
    required this.email,
    required this.phone,
    this.roleName,
    required this.permissions,
    required this.wasBlocked,
    required this.accountCreatedAt,
    required this.deletedAt,
    this.remarks = '',
    this.restoredAt,
  });

  final String id;
  final String originalUserId;
  final String name;
  final String email;
  final String phone;
  final String? roleName;
  final List<String> permissions;
  final bool wasBlocked;
  final DateTime accountCreatedAt;
  final DateTime deletedAt;
  final String remarks;
  final DateTime? restoredAt;
  bool get canRestore => restoredAt == null;

  factory DeletedManager.fromJson(Json j) => DeletedManager(
        id: j['id'] as String,
        originalUserId: (j['originalUserId'] ?? j['userId'] ?? j['id']) as String,
        name: j['name'] as String,
        email: j['email'] as String,
        phone: (j['phone'] as String?) ?? '',
        roleName: j['roleName'] as String?,
        permissions: [for (final p in (j['permissions'] as List? ?? const [])) p as String],
        wasBlocked: j['wasBlocked'] == true,
        accountCreatedAt: _dt(j['accountCreatedAt'] ?? j['createdAt'] ?? j['deletedAt']),
        deletedAt: _dt(j['deletedAt']),
        remarks: (j['remarks'] as String?) ?? '',
        restoredAt: j['restoredAt'] == null ? null : _dt(j['restoredAt']),
      );
}

// ------------------------------------------------------------------ complaints
class ComplaintCategory {
  const ComplaintCategory({required this.id, required this.name, required this.subcategories});

  final String id;
  final String name;
  final List<ComplaintSubcategory> subcategories;

  factory ComplaintCategory.fromJson(Json j) => ComplaintCategory(
        id: j['id'] as String,
        name: j['name'] as String,
        subcategories: [for (final s in _list(j['subcategories'])) ComplaintSubcategory.fromJson(s)],
      );
}

class ComplaintSubcategory {
  const ComplaintSubcategory({required this.id, required this.name});

  final String id;
  final String name;

  factory ComplaintSubcategory.fromJson(Json j) =>
      ComplaintSubcategory(id: j['id'] as String, name: j['name'] as String);
}

/// open → in_progress → solved/closed; `escalated` means the admin has it.
enum ComplaintStatus { open, inProgress, escalated, solved, closed }

ComplaintStatus complaintStatusFrom(String v) => switch (v) {
      'in_progress' => ComplaintStatus.inProgress,
      'escalated' => ComplaintStatus.escalated,
      'solved' => ComplaintStatus.solved,
      'closed' => ComplaintStatus.closed,
      _ => ComplaintStatus.open,
    };

String complaintStatusLabel(ComplaintStatus s) => switch (s) {
      ComplaintStatus.open => 'Open',
      ComplaintStatus.inProgress => 'In progress',
      ComplaintStatus.escalated => 'With admin',
      ComplaintStatus.solved => 'Solved',
      ComplaintStatus.closed => 'Closed',
    };

class Complaint {
  const Complaint({
    required this.id,
    required this.ticketNo,
    required this.subject,
    required this.description,
    required this.category,
    required this.subcategory,
    required this.incidentAt,
    required this.status,
    required this.createdAt,
    required this.updatedAt,
    this.orderReference,
    this.resolution,
    this.resolvedAt,
    this.customerId,
    this.customerName,
    this.customerPhone,
    this.customerEmail,
    this.assignedLevel,
    this.slaDueAt,
    this.escalatedAt,
    this.escalationReason,
    this.firstResponseAt,
    this.lastActorName,
    this.closedAt,
    this.assignedOfficerName,
    this.createdByName,
    this.createdByRole,
  });

  final String id;
  final String ticketNo;
  final String subject;
  final String description;
  final String category;
  final String subcategory;
  final DateTime incidentAt;
  final ComplaintStatus status;
  final DateTime createdAt;
  final DateTime updatedAt;
  final String? orderReference;
  final String? resolution;
  final DateTime? resolvedAt;

  // Staff-only fields (null in the customer's view).
  final String? customerId;
  final String? customerName;
  final String? customerPhone;
  final String? customerEmail;
  final String? assignedLevel;
  final DateTime? slaDueAt;
  final DateTime? escalatedAt;
  final String? escalationReason;
  final DateTime? firstResponseAt;
  final String? lastActorName;
  final DateTime? closedAt;
  final String? assignedOfficerName;
  /// Staff only: who raised it (differs from the customer when raised on their behalf).
  final String? createdByName;
  final String? createdByRole;

  bool get isFinished => status == ComplaintStatus.solved || status == ComplaintStatus.closed;
  bool get withAdmin => assignedLevel == 'admin';

  factory Complaint.fromJson(Json j) => Complaint(
        id: j['id'] as String,
        ticketNo: j['ticketNo'] as String,
        subject: j['subject'] as String,
        description: (j['description'] as String?) ?? '',
        category: (j['category'] as String?) ?? '',
        subcategory: (j['subcategory'] as String?) ?? '',
        incidentAt: _dt(j['incidentAt']),
        status: complaintStatusFrom(j['status'] as String),
        createdAt: _dt(j['createdAt']),
        updatedAt: _dt(j['updatedAt']),
        orderReference: j['orderReference'] as String?,
        resolution: j['resolution'] as String?,
        resolvedAt: _dtn(j['resolvedAt']),
        customerId: j['customerId'] as String?,
        customerName: j['customerName'] as String?,
        customerPhone: j['customerPhone'] as String?,
        customerEmail: j['customerEmail'] as String?,
        assignedLevel: j['assignedLevel'] as String?,
        slaDueAt: _dtn(j['slaDueAt']),
        escalatedAt: _dtn(j['escalatedAt']),
        escalationReason: j['escalationReason'] as String?,
        firstResponseAt: _dtn(j['firstResponseAt']),
        lastActorName: j['lastActorName'] as String?,
        closedAt: _dtn(j['closedAt']),
        assignedOfficerName: j['assignedOfficerName'] as String?,
        createdByName: j['createdByName'] as String?,
        createdByRole: j['createdByRole'] as String?,
      );
}

class ComplaintAttachment {
  const ComplaintAttachment({required this.id, required this.url, required this.publicId});

  final String id;
  final String url;
  final String publicId;

  factory ComplaintAttachment.fromJson(Json j) => ComplaintAttachment(
        id: j['id'] as String,
        url: j['url'] as String,
        publicId: (j['publicId'] as String?) ?? '',
      );
}

class ComplaintComment {
  const ComplaintComment({
    required this.id,
    required this.authorRole,
    required this.authorName,
    required this.internal,
    required this.kind,
    required this.body,
    required this.createdAt,
    required this.attachments,
  });

  final String id;
  final String authorRole;
  final String authorName;

  /// Internal comments are only ever returned to the admin and authorised managers.
  final bool internal;
  final String kind;
  final String body;
  final DateTime createdAt;
  final List<ComplaintAttachment> attachments;

  bool get isSystem => authorRole == 'system' || kind == 'system';

  factory ComplaintComment.fromJson(Json j) => ComplaintComment(
        id: j['id'] as String,
        authorRole: (j['authorRole'] as String?) ?? '',
        authorName: (j['authorName'] as String?) ?? '',
        internal: j['visibility'] == 'internal',
        kind: (j['kind'] as String?) ?? 'comment',
        body: (j['body'] as String?) ?? '',
        createdAt: _dt(j['createdAt']),
        attachments: [for (final a in _list(j['attachments'])) ComplaintAttachment.fromJson(a)],
      );
}

class ComplaintEvent {
  const ComplaintEvent({required this.kind, this.fromStatus, this.toStatus, this.note, required this.createdAt});

  final String kind;
  final String? fromStatus;
  final String? toStatus;
  final String? note;
  final DateTime createdAt;

  factory ComplaintEvent.fromJson(Json j) => ComplaintEvent(
        kind: j['kind'] as String,
        fromStatus: j['fromStatus'] as String?,
        toStatus: j['toStatus'] as String?,
        note: j['note'] as String?,
        createdAt: _dt(j['createdAt']),
      );
}

class ComplaintDetail {
  const ComplaintDetail({
    required this.complaint,
    required this.comments,
    required this.events,
    required this.attachments,
    required this.canAct,
    required this.canInternal,
    required this.canEscalate,
  });

  final Complaint complaint;
  final List<ComplaintComment> comments;
  final List<ComplaintEvent> events;
  final List<ComplaintAttachment> attachments;

  /// What the *server* says the viewer may do now (the UI only mirrors it).
  final bool canAct;
  final bool canInternal;
  final bool canEscalate;

  factory ComplaintDetail.fromJson(Json j) {
    final c = Map<String, dynamic>.from((j['complaint'] ?? j) as Map);
    return ComplaintDetail(
      complaint: Complaint.fromJson(c),
      comments: [for (final m in _list(j['comments'])) ComplaintComment.fromJson(m)],
      events: [for (final e in _list(j['events'])) ComplaintEvent.fromJson(e)],
      attachments: [for (final a in _list(j['attachments'])) ComplaintAttachment.fromJson(a)],
      canAct: j['canAct'] == true,
      canInternal: j['canInternal'] == true,
      canEscalate: j['canEscalate'] == true,
    );
  }
}

class ComplaintPage {
  const ComplaintPage({required this.items, required this.counts});

  final List<Complaint> items;
  final Map<String, int> counts;

  factory ComplaintPage.fromJson(Json j) => ComplaintPage(
        items: [for (final c in _list(j['items'])) Complaint.fromJson(c)],
        counts: {
          for (final e in ((j['counts'] as Map?) ?? const {}).entries) e.key as String: _int(e.value),
        },
      );
}

/// Business-hours configuration used by the 6-working-hour escalation rule.
class SlaSettings {
  const SlaSettings({
    required this.timezone,
    required this.workDays,
    required this.dayStart,
    required this.dayEnd,
    required this.slaHours,
    required this.ticketPrefix,
    required this.holidays,
  });

  final String timezone;

  /// ISO weekdays: 1 = Monday … 7 = Sunday.
  final List<int> workDays;
  final String dayStart; // HH:mm
  final String dayEnd; // HH:mm
  final num slaHours;
  final String ticketPrefix;
  final List<SlaHoliday> holidays;

  factory SlaSettings.fromJson(Json j) => SlaSettings(
        timezone: j['timezone'] as String,
        workDays: [for (final d in (j['workDays'] as List? ?? const [])) _int(d)],
        dayStart: j['dayStart'] as String,
        dayEnd: j['dayEnd'] as String,
        slaHours: j['slaHours'] as num,
        ticketPrefix: (j['ticketPrefix'] as String?) ?? 'TT',
        holidays: [for (final h in _list(j['holidays'])) SlaHoliday.fromJson(h)],
      );
}

class SlaHoliday {
  const SlaHoliday({required this.day, required this.label});

  /// yyyy-MM-dd
  final String day;
  final String label;

  factory SlaHoliday.fromJson(Json j) => SlaHoliday(day: j['day'] as String, label: (j['label'] as String?) ?? '');
}

// ------------------------------------------------------------------ chat
class ChatSession {
  const ChatSession({
    required this.id,
    required this.connected,
    required this.createdAt,
    this.lastMessageAt,
    required this.hasOfficerReply,
    required this.inactivitySeconds,
    this.customerId,
    this.customerName,
    this.officerName,
    this.disconnectedAt,
    this.resumed = false,
  });

  final String id;
  final bool connected;
  final DateTime createdAt;
  final DateTime? lastMessageAt;
  final bool hasOfficerReply;
  final int inactivitySeconds;
  final String? customerId;
  final String? customerName;
  final String? officerName;
  final DateTime? disconnectedAt;
  final bool resumed;

  factory ChatSession.fromJson(Json j) => ChatSession(
        id: j['id'] as String,
        connected: j['connected'] == true,
        createdAt: _dt(j['createdAt']),
        lastMessageAt: _dtn(j['lastMessageAt']),
        hasOfficerReply: j['hasOfficerReply'] == true,
        inactivitySeconds: j['inactivitySeconds'] == null ? 180 : _int(j['inactivitySeconds']),
        customerId: j['customerId'] as String?,
        customerName: j['customerName'] as String?,
        officerName: j['officerName'] as String?,
        disconnectedAt: _dtn(j['disconnectedAt']),
        resumed: j['resumed'] == true,
      );
}

class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.sessionId,
    required this.senderId,
    required this.senderRole,
    this.senderName,
    required this.body,
    required this.unreadable,
    required this.createdAt,
  });

  final String id;
  final String sessionId;
  final String senderId;
  final String senderRole;
  final String? senderName;

  /// Decrypted text; null only when [unreadable] (tampered or unknown key).
  final String? body;
  final bool unreadable;

  /// The ORIGINAL send time, kept as stored.
  final DateTime createdAt;

  bool get fromCustomer => senderRole == 'customer';

  factory ChatMessage.fromJson(Json j) => ChatMessage(
        id: j['id'] as String,
        sessionId: j['sessionId'] as String,
        senderId: j['senderId'] as String,
        senderRole: j['senderRole'] as String,
        senderName: j['senderName'] as String?,
        body: j['body'] as String?,
        unreadable: j['unreadable'] == true,
        createdAt: _dt(j['createdAt']),
      );
}

class ChatHistoryEntry {
  const ChatHistoryEntry({
    required this.id,
    required this.startedAt,
    required this.closedAt,
    required this.closedByRole,
    required this.messageCount,
    this.customerId,
    this.customerName,
    this.officerName,
    this.closeReason,
  });

  final String id;
  final DateTime startedAt;
  final DateTime closedAt;
  final String closedByRole;
  /// customer | officer | admin | inactivity
  final String? closeReason;
  final int messageCount;
  final String? customerId;
  final String? customerName;
  final String? officerName;

  factory ChatHistoryEntry.fromJson(Json j) => ChatHistoryEntry(
        id: j['id'] as String,
        startedAt: _dt(j['startedAt']),
        closedAt: _dt(j['closedAt']),
        closedByRole: (j['closedByRole'] as String?) ?? '',
        messageCount: _int(j['messageCount'] ?? 0),
        customerId: j['customerId'] as String?,
        customerName: j['customerName'] as String?,
        officerName: j['officerName'] as String?,
        closeReason: j['closeReason'] as String?,
      );
}

/// One closed chat in the admin report (metadata only; message text is never exported).
class ChatReportRow {
  const ChatReportRow({
    required this.id,
    required this.customerName,
    required this.customerEmail,
    required this.customerPhone,
    required this.officerName,
    required this.startedAt,
    required this.closedAt,
    required this.durationSeconds,
    required this.messageCount,
    required this.closeReason,
    required this.closedByName,
  });

  final String id;
  final String customerName;
  final String customerEmail;
  final String customerPhone;
  final String? officerName;
  final DateTime startedAt;
  final DateTime closedAt;
  final int durationSeconds;
  final int messageCount;
  final String closeReason;
  final String? closedByName;

  factory ChatReportRow.fromJson(Json j) => ChatReportRow(
        id: j['id'] as String,
        customerName: (j['customerName'] as String?) ?? '',
        customerEmail: (j['customerEmail'] as String?) ?? '',
        customerPhone: (j['customerPhone'] as String?) ?? '',
        officerName: j['officerName'] as String?,
        startedAt: _dt(j['startedAt']),
        closedAt: _dt(j['closedAt']),
        durationSeconds: _int(j['durationSeconds'] ?? 0),
        messageCount: _int(j['messageCount'] ?? 0),
        closeReason: (j['closeReason'] as String?) ?? '',
        closedByName: j['closedByName'] as String?,
      );
}

class ChatReportPage {
  const ChatReportPage({
    required this.items,
    required this.total,
    required this.avgDurationSeconds,
    required this.totalMessages,
    required this.byReason,
    this.truncated = false,
  });

  final List<ChatReportRow> items;
  final int total;
  final int avgDurationSeconds;
  final int totalMessages;
  final Map<String, int> byReason;
  final bool truncated;

  factory ChatReportPage.fromJson(Json j) {
    final s = Map<String, dynamic>.from((j['summary'] as Map?) ?? const {});
    return ChatReportPage(
      items: [for (final e in (j['items'] as List? ?? const [])) ChatReportRow.fromJson(Map<String, dynamic>.from(e as Map))],
      total: _int(s['total'] ?? 0),
      avgDurationSeconds: _int(s['avgDurationSeconds'] ?? 0),
      totalMessages: _int(s['totalMessages'] ?? 0),
      byReason: {for (final e in ((s['byReason'] as Map?) ?? const {}).entries) '${e.key}': _int(e.value)},
      truncated: j['truncated'] == true,
    );
  }
}

/// Filters of the admin chat report. Dates are calendar days in the shop's time zone.
class ChatReportFilter {
  const ChatReportFilter({this.from, this.to, this.search = '', this.reason, this.minSeconds, this.maxSeconds});

  final DateTime? from;
  final DateTime? to;
  final String search;
  final String? reason;
  final int? minSeconds;
  final int? maxSeconds;

  static String _day(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  Json toJson() => {
        if (from != null) 'from': _day(from!),
        if (to != null) 'to': _day(to!),
        if (search.trim().isNotEmpty) 'search': search.trim(),
        if (reason != null) 'reason': reason,
        if (minSeconds != null) 'minSeconds': minSeconds,
        if (maxSeconds != null) 'maxSeconds': maxSeconds,
      };
}

/// A customer found by staff who raise a complaint on the customer's behalf.
class CustomerLookup {
  const CustomerLookup({required this.id, required this.name, required this.phone, required this.email, this.suspended = false});

  final String id;
  final String name;
  final String phone;
  final String email;
  final bool suspended;

  factory CustomerLookup.fromJson(Json j) => CustomerLookup(
        id: j['id'] as String,
        name: (j['name'] as String?) ?? '',
        phone: (j['phone'] as String?) ?? '',
        email: (j['email'] as String?) ?? '',
        suspended: j['suspended'] == true,
      );
}

/// Result of a bulk import. [ok] is true only when EVERYTHING was applied; otherwise nothing changed
/// and [errors] lists the problems with their spreadsheet row numbers (header = row 1).
class ImportResult {
  const ImportResult({required this.ok, required this.errors, required this.count});

  final bool ok;
  final List<({int row, String message})> errors;
  final int count;

  factory ImportResult.fromJson(Json j, String countKey) => ImportResult(
        ok: j['ok'] == true,
        errors: [
          for (final e in (j['errors'] as List? ?? const []))
            (row: _int((e as Map)['row'] ?? 0), message: '${e['message']}'),
        ],
        count: _int(j[countKey] ?? 0),
      );
}
