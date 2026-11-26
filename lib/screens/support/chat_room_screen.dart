import 'package:flutter/material.dart';

import '../../core/app_exception.dart';
import '../../core/format.dart';
import '../../core/theme.dart';
import '../../models/support.dart';
import '../../providers/chat_room_controller.dart';
import '../../widgets/common.dart';
import 'support_widgets.dart';

/// A live conversation. Used by the customer, by officers/admin and (read
/// only) for archived chats.
class ChatRoomScreen extends StatefulWidget {
  const ChatRoomScreen({
    super.key,
    required this.sessionId,
    required this.title,
    required this.asCustomer,
    this.archived = false,
    this.connected = true,
    this.inactivitySeconds = 180,
  });

  final String sessionId;
  final String title;
  final bool asCustomer;
  final bool archived;
  final bool connected;
  final int inactivitySeconds;

  @override
  State<ChatRoomScreen> createState() => _ChatRoomScreenState();
}

class _ChatRoomScreenState extends State<ChatRoomScreen> {
  ChatRoomController? _c;
  final TextEditingController _text = TextEditingController();
  final ScrollController _scroll = ScrollController();
  int _shown = 0;
  bool _resuming = false;

  @override
  void initState() {
    super.initState();
    final repo = supportRepo(context);
    if (repo != null) {
      final c = ChatRoomController(
        repo,
        sessionId: widget.sessionId,
        asCustomer: widget.asCustomer,
        archived: widget.archived,
        connected: widget.connected,
        inactivity: Duration(seconds: widget.inactivitySeconds),
      );
      c.addListener(_onChange);
      _c = c;
      c.start();
    }
  }

  @override
  void dispose() {
    _c?.removeListener(_onChange);
    _c?.dispose();
    _text.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onChange() {
    if (!mounted) return;
    setState(() {});
    final n = _c?.messages.length ?? 0;
    if (n != _shown) {
      _shown = n;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) {
          _scroll.animateTo(_scroll.position.maxScrollExtent,
              duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
        }
      });
    }
  }

  Future<void> _send() async {
    final c = _c;
    if (c == null) return;
    final text = _text.text;
    if (text.trim().isEmpty) return;
    final ok = await c.send(text);
    if (!mounted) return;
    if (ok) {
      _text.clear();
    } else if (c.sendError != null) {
      showAppSnack(context, c.sendError!, error: true);
    }
  }

  Future<void> _close() async {
    final c = _c;
    if (c == null) return;
    final ok = await confirmDialog(
      context,
      title: 'Close this chat?',
      message: widget.asCustomer
          ? 'The conversation is saved to your chat history. A new chat will start from scratch.'
          : 'The conversation is archived to Chat History and the customer is notified.',
      confirmLabel: 'Close chat',
      destructive: true,
    );
    if (!ok || !mounted) return;
    try {
      await c.close();
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) showAppSnack(context, errorText(e), error: true);
    }
  }

  Future<void> _resume() async {
    final c = _c;
    if (c == null || _resuming) return;
    setState(() => _resuming = true);
    try {
      await c.resume();
    } catch (e) {
      if (mounted) showAppSnack(context, errorText(e), error: true);
    } finally {
      if (mounted) setState(() => _resuming = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = _c;
    if (c == null) {
      return Scaffold(
        appBar: AppBar(title: Text(widget.title)),
        body: const EmptyState(
          icon: Icons.cloud_off_outlined,
          title: 'Needs the live backend',
          message: 'Support chat is available when the app is connected to the server.',
        ),
      );
    }
    final disconnected = widget.asCustomer && !c.archived && !c.connected;
    final session = c.session;
    final staffNote = !widget.asCustomer && session != null && !session.connected && !c.archived
        ? 'The customer is disconnected (inactive). They can resume this chat.'
        : null;

    Widget body = Column(
      children: [
        if (c.archived)
          const _Banner(
            icon: Icons.lock_outline,
            text: 'This chat is closed. The conversation is kept in Chat History.',
            color: AppColors.muted,
          ),
        if (disconnected)
          _Banner(
            icon: Icons.wifi_off,
            text: 'You were disconnected after being inactive. Your chat is still open.',
            color: AppColors.warning,
            action: TextButton(
              onPressed: _resuming ? null : _resume,
              child: _resuming
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('Resume chat'),
            ),
          ),
        if (staffNote != null) _Banner(icon: Icons.wifi_off, text: staffNote, color: AppColors.warning),
        Expanded(
          child: c.loading
              ? const Center(child: CircularProgressIndicator())
              : c.error != null && c.messages.isEmpty
                  ? ErrorState(message: c.error!, onRetry: () => c.start())
                  : c.messages.isEmpty
                      ? const EmptyState(
                          icon: Icons.chat_bubble_outline,
                          title: 'No messages yet',
                          message: 'Say hello to get started.',
                        )
                      : ListView.builder(
                          controller: _scroll,
                          padding: const EdgeInsets.all(16),
                          itemCount: c.messages.length,
                          itemBuilder: (context, i) => _Bubble(
                            message: c.messages[i],
                            mine: widget.asCustomer ? c.messages[i].fromCustomer : !c.messages[i].fromCustomer,
                          ),
                        ),
        ),
        if (c.canWrite)
          Material(
            color: Colors.white,
            elevation: 6,
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _text,
                        minLines: 1,
                        maxLines: 4,
                        maxLength: 2000,
                        textInputAction: TextInputAction.send,
                        onChanged: (_) => c.noteActivity(),
                        onSubmitted: (_) => _send(),
                        decoration: const InputDecoration(counterText: '', hintText: 'Type a message'),
                      ),
                    ),
                    const SizedBox(width: 6),
                    IconButton.filled(
                      tooltip: 'Send',
                      onPressed: c.sending ? null : _send,
                      icon: c.sending
                          ? const SizedBox(
                              width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                          : const Icon(Icons.send),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );

    if (widget.asCustomer) {
      // Any tap or scroll counts as the customer being present.
      body = Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (_) => c.noteActivity(),
        onPointerMove: (_) => c.noteActivity(),
        child: body,
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title),
        actions: [
          if (!c.archived)
            IconButton(tooltip: 'Close chat', icon: const Icon(Icons.close), onPressed: _close),
        ],
      ),
      body: body,
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.icon, required this.text, required this.color, this.action});

  final IconData icon;
  final String text;
  final Color color;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      color: color.withValues(alpha: 0.12),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 13))),
          if (action != null) action!,
        ],
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.message, required this.mine});

  final ChatMessage message;
  final bool mine;

  @override
  Widget build(BuildContext context) {
    final m = message;
    final muted = Theme.of(context).textTheme.bodySmall?.copyWith(color: AppColors.muted);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Align(
        alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.8),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: mine ? AppColors.burgundy : Colors.white,
              border: mine ? null : Border.all(color: AppColors.border),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!mine && (m.senderName ?? '').isNotEmpty)
                  Text(m.senderName!, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
                Text(
                  m.unreadable ? 'This message could not be verified and is hidden.' : (m.body ?? ''),
                  style: TextStyle(
                    color: mine ? Colors.white : AppColors.ink,
                    fontStyle: m.unreadable ? FontStyle.italic : FontStyle.normal,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  formatDateTime(m.createdAt),
                  style: muted?.copyWith(color: mine ? Colors.white70 : AppColors.muted, fontSize: 11),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
