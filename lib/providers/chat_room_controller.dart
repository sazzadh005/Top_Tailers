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

  /// Customer link state. False after the 180 s inactivity rule disconnects them.
  bool connected;

  final List<ChatMessage> _messages = [];
  bool loading = true;
  bool sending = false;
  String? error;
  String? sendError;
  ChatSession? session;

  Timer? _idleTimer;
  Timer? _poll;
  StreamSubscription<void>? _pings;
  DateTime? _lastHeartbeat;
  bool _refreshing = false;
  bool _disposed = false;
  int _tick = 0;

  List<ChatMessage> get messages => List.unmodifiable(_messages);
  bool get canWrite => !archived && (!asCustomer || connected);

  /// Seconds left before the customer is disconnected (for an optional countdown).
  DateTime? idleDeadline;

  Future<void> start() async {
    _pings?.cancel();
    _poll?.cancel();
    await _refresh(initial: true);
    if (archived || _disposed) return;
    _pings = _repo.chatPings(sessionId).listen((_) => _refresh(), onError: (_) {});
    _poll = Timer.periodic(pollInterval, (_) => _onPoll());
    if (asCustomer && connected) _armIdle();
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
        // Closed by an officer: one last read picks up the archived copy.
        await _refresh();
        if (!archived) archived = true;
        _stopTimers();
        _safeNotify();
        return;
      }
      session = s;
      if (!s.connected && connected) {
        connected = false;
        _idleTimer?.cancel();
        idleDeadline = null;
      }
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
  /// Call on genuine interaction (typing, tapping, scrolling, sending).
  void noteActivity() {
    if (!asCustomer || !connected || archived) return;
    _armIdle();
    final now = DateTime.now();
    final last = _lastHeartbeat;
    if (last == null || now.difference(last) >= heartbeatEvery) {
      _lastHeartbeat = now;
      _repo.chatHeartbeat(sessionId).catchError((Object e) {
        // The server is the source of truth: if it already disconnected us, mirror that.
        if (!_disposed && e is AppException && e.message.toLowerCase().contains('disconnected')) {
          _markDisconnected();
        }
      });
    }
  }

  void _armIdle() {
    _idleTimer?.cancel();
    idleDeadline = DateTime.now().add(inactivity);
    _idleTimer = Timer(inactivity, _onIdle);
  }

  Future<void> _onIdle() async {
    if (_disposed || !connected || archived) return;
    try {
      await _repo.chatDisconnect(sessionId);
    } catch (_) {
      // Even if the call fails, the server disconnects on its own schedule.
    }
    _markDisconnected();
  }

  void _markDisconnected() {
    if (_disposed) return;
    connected = false;
    idleDeadline = null;
    _idleTimer?.cancel();
    _safeNotify();
  }

  /// Resumes the SAME active chat after an inactivity disconnect.
  Future<void> resume() async {
    final s = await _repo.startChat();
    if (_disposed) return;
    if (s.id != sessionId) {
      // The previous chat was closed meanwhile; the screen starts a fresh one.
      throw AppException('That chat was closed. Start a new chat.');
    }
    session = s;
    connected = true;
    _lastHeartbeat = DateTime.now();
    _armIdle();
    await _refresh();
    _safeNotify();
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
      if (asCustomer) {
        _lastHeartbeat = DateTime.now();
        _armIdle();
      }
      return true;
    } catch (e) {
      sendError = errorText(e);
      if (asCustomer && sendError!.toLowerCase().contains('disconnected')) _markDisconnected();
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
    await _refresh();
    _safeNotify();
  }

  void _stopTimers() {
    _idleTimer?.cancel();
    _poll?.cancel();
    _pings?.cancel();
    _idleTimer = null;
    _poll = null;
    _pings = null;
    idleDeadline = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _stopTimers();
    super.dispose();
  }
}
