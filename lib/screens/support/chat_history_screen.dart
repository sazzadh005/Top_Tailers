import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/format.dart';
import '../../core/theme.dart';
import '../../providers/auth_provider.dart';
import '../../providers/chat_provider.dart';
import '../../providers/load_state.dart';
import '../../widgets/common.dart';
import 'chat_room_screen.dart';

/// Closed chats. Customers see their own; staff with chat permission see all.
/// [embedded] drops the Scaffold so it can live inside a tab.
class ChatHistoryScreen extends StatefulWidget {
  const ChatHistoryScreen({super.key, this.embedded = false});

  final bool embedded;

  @override
  State<ChatHistoryScreen> createState() => _ChatHistoryScreenState();
}

class _ChatHistoryScreenState extends State<ChatHistoryScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) context.read<ChatProvider>().loadHistory();
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = context.watch<ChatProvider>();
    final staff = context.select<AuthProvider, bool>((a) => a.user?.isStaff ?? false);
    Widget body;
    if (p.historyState == LoadState.loading && p.history.isEmpty) {
      body = const Center(child: CircularProgressIndicator());
    } else if (p.historyState == LoadState.error && p.history.isEmpty) {
      body = ErrorState(message: p.historyError ?? 'We could not load chat history.', onRetry: p.loadHistory);
    } else if (p.history.isEmpty) {
      body = const EmptyState(
        icon: Icons.history,
        title: 'No closed chats',
        message: 'Chats appear here after they are closed.',
      );
    } else {
      body = RefreshIndicator(
        onRefresh: p.loadHistory,
        child: ListView.separated(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          itemCount: p.history.length,
          separatorBuilder: (context, i) => const SizedBox(height: 12),
          itemBuilder: (context, i) {
            final h = p.history[i];
            final who = staff ? (h.customerName ?? 'Customer') : 'Support chat';
            return Card(
              child: ListTile(
                title: Text(who, style: const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: Text(
                  '${formatDateTime(h.startedAt)} to ${formatDateTime(h.closedAt)}\n'
                  '${h.messageCount} messages - closed by ${_closer(h.closedByRole)}'
                  '${staff && h.officerName != null ? ' - handled by ${h.officerName}' : ''}',
                  style: const TextStyle(color: AppColors.muted),
                ),
                isThreeLine: true,
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => ChatRoomScreen(
                      sessionId: h.id,
                      title: who,
                      asCustomer: !staff,
                      archived: true,
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      );
    }
    if (widget.embedded) return body;
    return Scaffold(appBar: AppBar(title: const Text('Chat history')), body: body);
  }

  String _closer(String role) => switch (role) {
        'customer' => 'the customer',
        'admin' => 'the admin',
        'officer' => 'a service officer',
        _ => role,
      };
}
