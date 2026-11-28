import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:top_tailers_/data/supabase/json_mappers.dart' show userFromJson;
import 'package:top_tailers_/models/app_user.dart';
import 'package:top_tailers_/models/support.dart';
import 'package:top_tailers_/providers/chat_room_controller.dart';
import 'package:top_tailers_/repositories/support_repository.dart';

/// Only the chat methods the controller uses; anything else fails loudly.
class _FakeSupport implements SupportRepository {
  final List<ChatMessage> stored = [];
  bool archived = false;
  bool disconnectCalled = false;
  int heartbeats = 0;
  int officerHeartbeats = 0;
  bool activeOnServer = true;
  final StreamController<void> pings = StreamController<void>.broadcast();

  ChatMessage msg(String id, String role, DateTime at, String body) => ChatMessage(
        id: id,
        sessionId: 's1',
        senderId: role == 'customer' ? 'c1' : 'o1',
        senderRole: role,
        body: body,
        unreadable: false,
        createdAt: at,
      );

  @override
  Future<ChatFetch> chatMessages(String sessionId, {DateTime? after}) async => ChatFetch(
        scope: archived ? 'history' : 'active',
        // The server uses >= on the cursor, so the boundary message repeats.
        messages: [for (final m in stored) if (after == null || !m.createdAt.isBefore(after)) m],
      );

  @override
  Stream<void> chatPings(String sessionId) => pings.stream;

  @override
  Future<void> chatHeartbeat(String sessionId) async => heartbeats++;

  @override
  Future<void> chatOfficerHeartbeat(String sessionId) async => officerHeartbeats++;

  @override
  Future<void> chatDisconnect(String sessionId) async => disconnectCalled = true;

  @override
  Future<ChatSession?> myActiveChat() async => activeOnServer
      ? ChatSession(
          id: 's1',
          connected: !disconnectCalled,
          createdAt: DateTime(2026),
          hasOfficerReply: false,
          inactivitySeconds: 180)
      : null;

  @override
  Future<ChatSession> startChat() async => ChatSession(
        id: 's1',
        connected: true,
        createdAt: DateTime(2026),
        hasOfficerReply: false,
        inactivitySeconds: 180,
        resumed: true,
      );

  @override
  Future<ChatMessage> sendChatMessage(String sessionId, String body) async {
    final m = msg('m${stored.length + 1}', 'customer', DateTime.now(), body);
    stored.add(m);
    return m;
  }

  @override
  Future<void> closeChat(String sessionId) async => archived = true;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('${invocation.memberName}');
}

void main() {
  group('AppUser roles', () {
    Map<String, dynamic> userJson(String role, {List<String>? perms}) => {
          'id': 'u1',
          'name': 'Rahim Uddin',
          'email': 'r@example.com',
          'role': role,
          'createdAt': '2026-01-01T00:00:00Z',
          if (perms != null) 'permissions': perms,
          if (perms != null) 'managerRole': 'Complaint Handler',
        };

    test('manager gets only the permissions of the role', () {
      final u = userFromJson(userJson('manager', perms: ['complaints.view', 'complaints.act']));
      expect(u.role, UserRole.manager);
      expect(u.isStaff, isTrue);
      expect(u.can('complaints.view'), isTrue);
      expect(u.can('chat.support'), isFalse);
      expect(u.managerRole, 'Complaint Handler');
    });

    test('admin holds every permission, customer none', () {
      final a = userFromJson(userJson('admin'));
      final c = userFromJson(userJson('customer'));
      expect(a.can('chat.support'), isTrue);
      expect(c.can('complaints.view'), isFalse);
      expect(c.isCustomer, isTrue);
      expect(c.isStaff, isFalse);
    });

    test('copyWith keeps role and permissions', () {
      final u = userFromJson(userJson('manager', perms: ['chat.support'])).copyWith(name: 'New');
      expect(u.isManager, isTrue);
      expect(u.can('chat.support'), isTrue);
    });
  });

  group('support models', () {
    test('complaint status mapping and customer view has no staff fields', () {
      final c = Complaint.fromJson({
        'id': 'c1',
        'ticketNo': 'TT-C20261124AB12CD',
        'subject': 'Late',
        'description': 'It was late',
        'category': 'Order & Delivery',
        'subcategory': 'Late delivery',
        'incidentAt': '2026-11-23T10:00:00Z',
        'status': 'in_progress',
        'createdAt': '2026-11-24T10:00:00Z',
        'updatedAt': '2026-11-24T10:00:00Z',
      });
      expect(c.status, ComplaintStatus.inProgress);
      expect(c.customerPhone, isNull);
      expect(c.slaDueAt, isNull);
      expect(complaintStatusLabel(ComplaintStatus.escalated), 'With admin');
    });

    test('internal comments are flagged from visibility', () {
      final m = ComplaintComment.fromJson({
        'id': 'm1',
        'authorRole': 'manager',
        'authorName': 'M',
        'visibility': 'internal',
        'kind': 'comment',
        'body': 'note',
        'createdAt': '2026-11-24T10:00:00Z',
        'attachments': <Object>[],
      });
      expect(m.internal, isTrue);
    });

    test('complaint detail parses server permissions', () {
      final d = ComplaintDetail.fromJson({
        'id': 'c1',
        'ticketNo': 'TT-C20261124AB12CD',
        'subject': 'S',
        'description': 'D',
        'category': 'A',
        'subcategory': 'B',
        'incidentAt': '2026-11-23T10:00:00Z',
        'status': 'open',
        'createdAt': '2026-11-24T10:00:00Z',
        'updatedAt': '2026-11-24T10:00:00Z',
        'comments': <Object>[],
        'events': <Object>[],
        'attachments': <Object>[],
        'canAct': true,
        'canInternal': false,
        'canEscalate': false,
      });
      expect(d.canAct, isTrue);
      expect(d.canInternal, isFalse);
    });
  });

  group('ChatRoomController', () {
    test('loads messages, de-duplicates the repeated boundary message and sorts', () async {
      final repo = _FakeSupport();
      final t = DateTime.utc(2026, 11, 24, 10);
      repo.stored.addAll([repo.msg('a', 'customer', t, 'hi'), repo.msg('b', 'officer', t.add(const Duration(seconds: 5)), 'hello')]);
      final c = ChatRoomController(repo, sessionId: 's1', asCustomer: true, pollInterval: const Duration(hours: 1));
      await c.start();
      repo.pings.add(null);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(c.messages.map((m) => m.id), ['a', 'b']);
      c.dispose();
    });

    test('the client never ends or disconnects a chat on its own timer (the server decides)', () async {
      final repo = _FakeSupport();
      final c = ChatRoomController(
        repo,
        sessionId: 's1',
        asCustomer: true,
        inactivity: const Duration(milliseconds: 40),
        pollInterval: const Duration(hours: 1),
      );
      await c.start();
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(repo.disconnectCalled, isFalse);
      expect(c.ended, isFalse);
      expect(c.canWrite, isTrue);
      c.dispose();
    });

    test('when the server has closed the chat the customer sees it ended and cannot write', () async {
      final repo = _FakeSupport();
      final c = ChatRoomController(repo, sessionId: 's1', asCustomer: true, pollInterval: const Duration(milliseconds: 30));
      await c.start();
      expect(c.canWrite, isTrue);
      repo.activeOnServer = false;   // closed server-side (both sides idle, or an officer closed it)
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(c.ended, isTrue);
      expect(c.canWrite, isFalse);
      expect(await c.send('too late'), isFalse);
      c.dispose();
    });

    test('customer activity pings the customer heartbeat, officer activity the officer heartbeat', () async {
      final repo = _FakeSupport();
      final cust = ChatRoomController(repo, sessionId: 's1', asCustomer: true, pollInterval: const Duration(hours: 1));
      await cust.start();
      cust.noteActivity();
      expect(repo.heartbeats, 1);
      expect(repo.officerHeartbeats, 0);
      cust.dispose();
      final officer = ChatRoomController(repo, sessionId: 's1', asCustomer: false, pollInterval: const Duration(hours: 1));
      await officer.start();
      officer.noteActivity();
      expect(repo.officerHeartbeats, 1);
      officer.dispose();
    });

    test('send appends the message; close archives and becomes read-only', () async {
      final repo = _FakeSupport();
      final c = ChatRoomController(repo, sessionId: 's1', asCustomer: true, pollInterval: const Duration(hours: 1));
      await c.start();
      expect(await c.send('  hello  '), isTrue);
      expect(c.messages.single.body, 'hello');
      await c.close();
      expect(c.archived, isTrue);
      expect(c.canWrite, isFalse);
      expect(await c.send('again'), isFalse);
      c.dispose();
    });

  });
}
