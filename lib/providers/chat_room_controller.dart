import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/app_exception.dart';
import '../models/support.dart';
import '../repositories/support_repository.dart';

/// One open conversation (customer, officer/admin, or a read-only archived chat).
///
/// Owned by the chat screen (created in initState, disposed with it), so timers
/// and the realtime subscription can never outlive the screen.
///
/// Realtime only *pings*; the text is always fetched through the `chat` Edge
/// function, which decrypts it for authorised callers. A slow poll backs the
/// ping up so a missed realtime event can never leave a conversation stale.
class ChatRoomController extends ChangeNotifier {
  ChatRoomController(
    this._repo, {
    required this.sessionId,
    required this.asCustomer,
    this.archived = false,
    this.connected = true,
    this.inactivity = const Duration(seconds: 180),
    this.pollInterval = const Duration(seconds: 6),
    this.heartbeatEvery = const Duration(seconds: 15),
  });

  final SupportRepository _repo;
  final String sessionId;
  final bool asCustomer;
  final Duration inactivity;
  final Duration pollInterval;
  final Duration heartbeatEvery;

  /// Closed + archived: read-only.
  bool archived;

  /// Customer link state (false while they have left the screen). The SERVER decides when a chat ends.
  bool connected;

  /// The server closed the chat (inactivity on both sides, or the other party closed it).
  bool ended = false;

  final List<ChatMessage> _messages = [];
  bool loading = true;
  bool sending = false;
  String? error;
  String? sendError;
  ChatSession? session;

  Timer? _poll;
  StreamSubscription<void>? _pings;
  DateTime? _lastHeartbeat;
  bool _refreshing = false;
  bool _disposed = false;
  int _tick = 0;

  List<ChatMessage> get messages => List.unmodifiable(_messages);
  bool get canWrite => !archived && !ended;

  Future<void> start() async {
    _pings?.cancel();
    _poll?.cancel();
    await _refresh(initial: true);
    if (archived || _disposed) return;
    _pings = _repo.chatPings(sessionId).listen((_) => _refresh(), onError: (_) {});
    _poll = Timer.periodic(pollInterval, (_) => _onPoll());
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> _onPoll() async {
    _tick++;
    await _refresh();
    if (_disposed || archived) return;
    if (asCustomer) {
      await _syncCustomerState();
    } else if (_tick % 3 == 0) {
      await _syncStaffSession();
    }
  }

  Future<void> _refresh({bool initial = false}) async {
    if (_refreshing || _disposed) return;
    _refreshing = true;
    try {
      final after = _messages.isEmpty ? null : _messages.last.createdAt;
      final fetch = await _repo.chatMessages(sessionId, after: after);
      var changed = false;
      for (final m in fetch.messages) {
        if (_messages.any((x) => x.id == m.id)) continue;
        _messages.add(m);
        changed = true;
      }
      if (changed) {
        _messages.sort((a, b) {
          final c = a.createdAt.compareTo(b.createdAt);
          return c != 0 ? c : a.id.compareTo(b.id);
        });
      }
      if (fetch.archived && !archived) {
        archived = true;
        _stopTimers();
        changed = true;
      }
      error = null;
      if (changed || initial) {
        loading = false;
        _safeNotify();
      }
    } catch (e) {
      if (initial) {
        error = errorText(e);
        loading = false;
        _safeNotify();
      }
    } finally {
      _refreshing = false;
      if (initial && loading) {
        loading = false;
        _safeNotify();
      }
    }
  }

  Future<void> _syncCustomerState() async {
    try {
      final s = await _repo.myActiveChat();
      if (_disposed) return;
      if (s == null || s.id != sessionId) {
        // The server closed it (officer, or both sides idle). Customers have no chat history to re-read.
        ended = true;
        _stopTimers();
        _safeNotify();
        return;
      }
      session = s;
      _safeNotify();
    } catch (_) {
      // transient network error; the next tick retries
    }
  }

  Future<void> _syncStaffSession() async {
    try {
      final all = await _repo.chatSessions();
      if (_disposed) return;
      for (final s in all) {
        if (s.id == sessionId) {
          session = s;
          _safeNotify();
          return;
        }
      }
    } catch (_) {}
  }

  // ---------------------------------------------------------------- customer activity
  /// Call on genuine interaction (typing, tapping, scrolling, sending). Customers and officers both report it;
  /// the server closes the chat only when NEITHER has interacted for the configured time.
  void noteActivity() {
    if (archived || ended) return;
    final now = DateTime.now();
    final last = _lastHeartbeat;
    if (last != null && now.difference(last) < heartbeatEvery) return;
    _lastHeartbeat = now;
    final call = asCustomer ? _repo.chatHeartbeat(sessionId) : _repo.chatOfficerHeartbeat(sessionId);
    call.catchError((Object e) {
      // The server is the source of truth: if the chat has ended, mirror that.
      if (!_disposed && e is AppException && e.message.toLowerCase().contains('ended')) {
        ended = true;
        _stopTimers();
        _safeNotify();
      }
    });
  }

  /// Called when the customer leaves the screen (the chat itself stays open until the server closes it).
  Future<void> leave() async {
    if (!asCustomer || archived || ended) return;
    try {
      await _repo.chatDisconnect(sessionId);
    } catch (_) {}
  }

  // ---------------------------------------------------------------- send / close
  Future<bool> send(String text) async {
    final body = text.trim();
    if (body.isEmpty || sending || !canWrite) return false;
    sending = true;
    sendError = null;
    _safeNotify();
    try {
      final m = await _repo.sendChatMessage(sessionId, body);
      if (!_messages.any((x) => x.id == m.id)) {
        _messages.add(m);
        _messages.sort((a, b) => a.createdAt.compareTo(b.createdAt));
      }
      _lastHeartbeat = DateTime.now();
      return true;
    } catch (e) {
      sendError = errorText(e);
      if (sendError!.toLowerCase().contains('has ended')) {
        ended = true;
        _stopTimers();
      }
      return false;
    } finally {
      sending = false;
      _safeNotify();
    }
  }

  /// Closes the chat for good (customer or officer). The server archives the
  /// full conversation atomically; afterwards this controller is read-only.
  Future<void> close() async {
    await _repo.closeChat(sessionId);
    archived = true;
    connected = false;
    _stopTimers();
    if (!asCustomer) await _refresh();   // staff can still read the archived copy; customers have no history
    _safeNotify();
  }

  void _stopTimers() {
    _poll?.cancel();
    _pings?.cancel();
    _poll = null;
    _pings = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _stopTimers();
    super.dispose();
  }
}
