import 'package:flutter/foundation.dart';

import '../core/app_exception.dart';
import '../models/support.dart';
import '../repositories/support_repository.dart';
import 'load_state.dart';

/// Lists around support chat: the officer's Active Chats queue and the Chat
/// History table (the customer sees only their own; staff see all).
class ChatProvider extends ChangeNotifier {
  ChatProvider(this._repo);

  final SupportRepository? _repo;

  bool get available => _repo != null;

  SupportRepository get repo {
    final r = _repo;
    if (r == null) throw AppException('This feature needs the live backend.');
    return r;
  }

  List<ChatSession> _active = [];
  List<ChatHistoryEntry> _history = [];
  LoadState _activeState = LoadState.idle;
  LoadState _historyState = LoadState.idle;
  String? _activeError;
  String? _historyError;

  List<ChatSession> get active => _active;
  List<ChatHistoryEntry> get history => _history;
  LoadState get activeState => _activeState;
  LoadState get historyState => _historyState;
  String? get activeError => _activeError;
  String? get historyError => _historyError;

  Future<void> loadActive({bool quiet = false}) async {
    if (_repo == null) return;
    if (!quiet) {
      _activeState = LoadState.loading;
      _activeError = null;
      notifyListeners();
    }
    try {
      _active = await repo.chatSessions();
      _activeState = LoadState.ready;
      _activeError = null;
    } catch (e) {
      if (!quiet || _active.isEmpty) {
        _activeError = errorText(e);
        _activeState = LoadState.error;
      }
    }
    notifyListeners();
  }

  Future<void> loadHistory() async {
    if (_repo == null) return;
    _historyState = LoadState.loading;
    _historyError = null;
    notifyListeners();
    try {
      _history = await repo.chatHistory();
      _historyState = LoadState.ready;
    } catch (e) {
      _historyError = errorText(e);
      _historyState = LoadState.error;
    }
    notifyListeners();
  }

  void reset() {
    _active = [];
    _history = [];
    _activeState = LoadState.idle;
    _historyState = LoadState.idle;
    _activeError = null;
    _historyError = null;
    notifyListeners();
  }
}
