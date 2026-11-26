import 'package:flutter/material.dart';

import '../../core/app_exception.dart';
import '../../core/theme.dart';
import '../../models/support.dart';
import '../../widgets/common.dart';
import 'chat_history_screen.dart';
import 'chat_room_screen.dart';
import 'support_widgets.dart';

/// Customer entry to live support: start a chat, or continue the open one.
/// A closed chat is gone from here (it lives in Chat History) and a new chat
/// always starts clean.
class SupportChatScreen extends StatefulWidget {
  const SupportChatScreen({super.key});

  @override
  State<SupportChatScreen> createState() => _SupportChatScreenState();
}

class _SupportChatScreenState extends State<SupportChatScreen> {
  ChatSession? _active;
  bool _loading = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    final repo = supportRepo(context);
    if (repo == null) {
      setState(() => _loading = false);
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final s = await repo.myActiveChat();
      if (mounted) setState(() {
        _active = s;
        _loading = false;
      });
    } catch (e) {
      if (mounted) setState(() {
        _error = errorText(e);
        _loading = false;
      });
    }
  }

  /// Starts a new chat, or resumes the open one (the server decides which).
  Future<void> _open() async {
    final repo = supportRepo(context);
    if (repo == null || _busy) return;
    setState(() => _busy = true);
    try {
      final s = await repo.startChat();
      if (!mounted) return;
      setState(() => _busy = false);
      await Navigator.of(context).push(
        MaterialPageRoute<bool>(
          builder: (_) => ChatRoomScreen(
            sessionId: s.id,
            title: 'Support chat',
            asCustomer: true,
            connected: true,
            inactivitySeconds: s.inactivitySeconds,
          ),
        ),
      );
      if (mounted) _load();
    } catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        showAppSnack(context, errorText(e), error: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasActive = _active != null;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Live support'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const ChatHistoryScreen()),
            ),
            child: const Text('History'),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? ErrorState(message: _error!, onRetry: _load)
              : supportRepo(context) == null
                  ? const EmptyState(
                      icon: Icons.cloud_off_outlined,
                      title: 'Needs the live backend',
                      message: 'Support chat is available when the app is connected to the server.',
                    )
                  : Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Icon(Icons.support_agent, size: 72, color: AppColors.burgundy),
                          const SizedBox(height: 16),
                          Text(
                            hasActive ? 'You have a chat in progress' : 'Chat with our support team',
                            style: Theme.of(context).textTheme.titleLarge,
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 8),
                          Text(
                            hasActive
                                ? (_active!.connected
                                    ? 'Pick up where you left off.'
                                    : 'You were disconnected after being inactive. Continue to reconnect.')
                                : 'Messages are encrypted. If you are inactive for 3 minutes you are disconnected, '
                                    'and you can resume the same chat any time until you close it.',
                            style: const TextStyle(color: AppColors.muted),
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 24),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 360),
                            child: PrimaryButton(
                              label: hasActive ? 'Continue chat' : 'Start chat',
                              icon: Icons.chat_bubble_outline,
                              busy: _busy,
                              onPressed: _open,
                            ),
                          ),
                        ],
                      ),
                    ),
    );
  }
}
