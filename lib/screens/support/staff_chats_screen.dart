import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/format.dart';
import '../../core/theme.dart';
import '../../models/support.dart';
import '../../providers/auth_provider.dart';
import '../../providers/chat_provider.dart';
import '../../providers/load_state.dart';
import '../../widgets/common.dart';
import 'chat_history_screen.dart';
import 'chat_room_screen.dart';

/// Service officers (and the admin): Active Chats and Chat History as separate tables.
class StaffChatsScreen extends StatelessWidget {
  const StaffChatsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final canHistory = context.select<AuthProvider, bool>((a) => a.user?.can(Perm.chatHistory) ?? false);
    if (!canHistory) return const _ActiveChats();
    return const DefaultTabController(
      length: 2,
      child: Column(
        children: [
          TabBar(tabs: [Tab(text: 'Active chats'), Tab(text: 'Chat history')]),
          Expanded(
            child: TabBarView(children: [_ActiveChats(), ChatHistoryScreen(embedded: true)]),
          ),
        ],
      ),
    );
  }
}

class _ActiveChats extends StatefulWidget {
  const _ActiveChats();

  @override
  State<_ActiveChats> createState() => _ActiveChatsState();
}

class _ActiveChatsState extends State<_ActiveChats> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      context.read<ChatProvider>().loadActive();
      _timer = Timer.periodic(const Duration(seconds: 8), (_) {
        if (mounted) context.read<ChatProvider>().loadActive(quiet: true);
      });
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.watch<ChatProvider>();
    if (p.activeState == LoadState.loading && p.active.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (p.activeState == LoadState.error && p.active.isEmpty) {
      return ErrorState(message: p.activeError ?? 'We could not load chats.', onRetry: p.loadActive);
    }
    if (p.active.isEmpty) {
      return const EmptyState(
        icon: Icons.forum_outlined,
        title: 'No active chats',
        message: 'When a customer starts a chat it appears here.',
      );
    }
    return RefreshIndicator(
      onRefresh: p.loadActive,
      child: ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        itemCount: p.active.length,
        separatorBuilder: (context, i) => const SizedBox(height: 12),
        itemBuilder: (context, i) {
          final s = p.active[i];
          return Card(
            child: ListTile(
              leading: const CircleAvatar(
                backgroundColor: AppColors.border,
                child: Icon(Icons.person_outline, color: AppColors.muted),
              ),
              title: Text(s.customerName ?? 'Customer', style: const TextStyle(fontWeight: FontWeight.w700)),
              subtitle: Text(
                'Started ${formatDateTime(s.createdAt)}'
                '${s.lastMessageAt != null ? '\nLast message ${formatRelative(s.lastMessageAt!)}' : ''}',
                style: const TextStyle(color: AppColors.muted),
              ),
              isThreeLine: s.lastMessageAt != null,
              trailing: Wrap(
                spacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (!s.hasOfficerReply) const Pill(label: 'Waiting', color: AppColors.danger),
                  if (!s.connected) const Pill(label: 'Disconnected', color: AppColors.warning),
                  const Icon(Icons.chevron_right),
                ],
              ),
              onTap: () async {
                await Navigator.of(context).push(
                  MaterialPageRoute<bool>(
                    builder: (_) => ChatRoomScreen(
                      sessionId: s.id,
                      title: s.customerName ?? 'Customer',
                      asCustomer: false,
                    ),
                  ),
                );
                if (context.mounted) {
                  context.read<ChatProvider>().loadActive(quiet: true);
                  context.read<ChatProvider>().loadHistory();
                }
              },
            ),
          );
        },
      ),
    );
  }
}
