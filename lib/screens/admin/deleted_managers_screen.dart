import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_exception.dart';
import '../../core/format.dart';
import '../../core/theme.dart';
import '../../models/support.dart';
import '../../providers/load_state.dart';
import '../../providers/managers_provider.dart';
import '../../widgets/common.dart';
import '../support/support_widgets.dart';

/// Archive of managers the admin deleted. Same design as the deleted
/// customers list, and kept strictly separate from it.
class DeletedManagersScreen extends StatefulWidget {
  const DeletedManagersScreen({super.key});

  @override
  State<DeletedManagersScreen> createState() => _DeletedManagersScreenState();
}

class _DeletedManagersScreenState extends State<DeletedManagersScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) context.read<ManagersProvider>().loadDeleted();
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = context.watch<ManagersProvider>();
    final list = p.deletedManagers;
    Widget body;
    if (p.deletedState == LoadState.loading && list.isEmpty) {
      body = ListView.separated(
        padding: const EdgeInsets.all(16),
        itemCount: 3,
        separatorBuilder: (context, i) => const SizedBox(height: 12),
        itemBuilder: (context, i) => const SkeletonBox(height: 84, radius: 16),
      );
    } else if (p.deletedState == LoadState.error && list.isEmpty) {
      body = ErrorState(message: p.deletedError ?? 'We could not load deleted managers.', onRetry: p.loadDeleted);
    } else if (list.isEmpty) {
      body = const EmptyState(
        icon: Icons.person_off_outlined,
        title: 'No deleted managers',
        message: 'Managers you delete will be listed here with their details.',
      );
    } else {
      body = RefreshIndicator(
        onRefresh: p.loadDeleted,
        child: ListView.separated(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          itemCount: list.length,
          separatorBuilder: (context, i) => const SizedBox(height: 12),
          itemBuilder: (context, i) => _DeletedManagerCard(manager: list[i]),
        ),
      );
    }
    return Scaffold(appBar: AppBar(title: const Text('Deleted managers')), body: body);
  }
}

class _DeletedManagerCard extends StatelessWidget {
  const _DeletedManagerCard({required this.manager});

  final DeletedManager manager;

  /// Creates a NEW sign-in (same email and role) with a password the admin chooses. The old records stay archived.
  Future<void> _restore(BuildContext context) async {
    final p = context.read<ManagersProvider>();
    final pw = await promptText(
      context,
      title: 'Restore ${manager.name}',
      hint: 'New password (8 to 72 characters)',
      confirmLabel: 'Restore',
      minLength: 8,
      maxLength: 72,
    );
    if (pw == null || !context.mounted) return;
    try {
      await p.restoreDeleted(manager.id, password: pw, remarks: 'Restored by admin');
      if (context.mounted) showAppSnack(context, 'Manager restored');
    } catch (e) {
      if (context.mounted) showAppSnack(context, errorText(e), error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final m = manager;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        shape: const Border(),
        collapsedShape: const Border(),
        leading: const CircleAvatar(
          backgroundColor: AppColors.border,
          child: Icon(Icons.person_off_outlined, color: AppColors.muted),
        ),
        title: Text(m.name, style: const TextStyle(fontWeight: FontWeight.w800)),
        subtitle: Text(
          '${m.email}\nDeleted ${formatDateTime(m.deletedAt)}',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(color: AppColors.muted),
        ),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InfoRow(icon: Icons.mail_outline, label: 'Email', value: m.email),
          InfoRow(icon: Icons.phone_outlined, label: 'Phone', value: m.phone.isEmpty ? 'Not set' : m.phone),
          InfoRow(icon: Icons.admin_panel_settings_outlined, label: 'Role', value: m.roleName ?? 'None'),
          InfoRow(
            icon: Icons.block_outlined,
            label: 'Blocked when deleted',
            value: m.wasBlocked ? 'Yes' : 'No',
          ),
          InfoRow(icon: Icons.event_outlined, label: 'Account created', value: formatShortDate(m.accountCreatedAt)),
          InfoRow(icon: Icons.delete_outline, label: 'Account deleted', value: formatDateTime(m.deletedAt)),
          InfoRow(icon: Icons.badge_outlined, label: 'Manager ID', value: m.originalUserId),
          if (m.permissions.isNotEmpty)
            InfoRow(icon: Icons.verified_user_outlined, label: 'Permissions', value: m.permissions.join(', ')),
          if (m.remarks.isNotEmpty) InfoRow(icon: Icons.notes_outlined, label: 'Remarks', value: m.remarks),
          if (m.restoredAt != null)
            InfoRow(icon: Icons.restore_outlined, label: 'Restored', value: formatDateTime(m.restoredAt!))
          else
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: OutlinedButton.icon(
                  onPressed: () => _restore(context),
                  icon: const Icon(Icons.restore_outlined),
                  label: const Text('Restore manager'),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
