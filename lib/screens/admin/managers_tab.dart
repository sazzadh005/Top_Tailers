import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_exception.dart';
import '../../core/format.dart';
import '../../core/theme.dart';
import '../../models/support.dart';
import '../../providers/load_state.dart';
import '../../providers/managers_provider.dart';
import '../../widgets/common.dart';
import '../../widgets/ui.dart';
import '../support/support_widgets.dart';
import 'deleted_managers_screen.dart';
import 'manager_form_sheet.dart';
import 'manager_roles_screen.dart';

/// "Shop Managers" tab of the Users section. Admin only (the whole Users
/// section is only reachable from the admin console, and every call is
/// re-checked by the server).
class ManagersTab extends StatefulWidget {
  const ManagersTab({super.key});

  @override
  State<ManagersTab> createState() => _ManagersTabState();
}

class _ManagersTabState extends State<ManagersTab> {
  final TextEditingController _search = TextEditingController();
  String _query = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) context.read<ManagersProvider>().load();
    });
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action, String done) async {
    try {
      await action();
      if (mounted) showAppSnack(context, done);
    } catch (e) {
      if (mounted) showAppSnack(context, errorText(e), error: true);
    }
  }

  Future<void> _menu(ManagerAccount m, String choice) async {
    final p = context.read<ManagersProvider>();
    switch (choice) {
      case 'edit':
        await showManagerForm(context, existing: m);
      case 'role':
        await _changeRole(m);
      case 'block':
        final ok = await confirmDialog(
          context,
          title: 'Block ${m.name}?',
          message: 'They will be signed out and cannot use the app until you unblock them.',
          confirmLabel: 'Block',
          destructive: true,
        );
        if (!ok || !mounted) return;
        final why = await promptText(
          context,
          title: 'Remark for suspending ${m.name}',
          hint: 'Internal remark (never shown to the manager)',
          confirmLabel: 'Suspend',
          maxLength: 300,
        );
        if (why == null || !mounted) return;
        await _run(() => p.setBlocked(m.id, true, reason: why), 'Manager suspended');
      case 'unblock':
        final note = await promptText(
          context,
          title: 'Reactivate ${m.name}',
          hint: 'Internal remark (optional reason for reactivation)',
          confirmLabel: 'Reactivate',
          minLength: 0,
          maxLength: 300,
        );
        if (note == null || !mounted) return;
        await _run(() => p.setBlocked(m.id, false, reason: note), 'Manager reactivated');
      case 'password':
        await _resetPassword(m);
      case 'delete':
        final ok = await confirmDialog(
          context,
          title: 'Delete ${m.name}?',
          message: 'The account is removed and archived under "Deleted managers". This cannot be undone.',
          confirmLabel: 'Delete',
          destructive: true,
        );
        if (!ok || !mounted) return;
        final why = await promptText(
          context,
          title: 'Remark for deleting ${m.name}',
          hint: 'Internal remark kept with the archive',
          confirmLabel: 'Delete',
          maxLength: 300,
        );
        if (why == null || !mounted) return;
        await _run(() => p.delete(m.id, remarks: why), 'Manager deleted');
    }
  }

  Future<void> _changeRole(ManagerAccount m) async {
    final p = context.read<ManagersProvider>();
    final roleId = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text('Role for ${m.name}'),
        children: [
          for (final r in p.roles)
            SimpleDialogOption(
              onPressed: () => Navigator.of(ctx).pop(r.id),
              child: Row(
                children: [
                  Icon(r.id == m.roleId ? Icons.radio_button_checked : Icons.radio_button_off,
                      color: AppColors.burgundy, size: 20),
                  const SizedBox(width: 10),
                  Expanded(child: Text(r.name)),
                ],
              ),
            ),
        ],
      ),
    );
    if (roleId == null || roleId == m.roleId || !mounted) return;
    await _run(() => p.setRole(m.id, roleId), 'Role updated');
  }

  Future<void> _resetPassword(ManagerAccount m) async {
    final pw = await promptText(
      context,
      title: 'New password for ${m.name}',
      hint: '8 to 72 characters',
      confirmLabel: 'Set password',
      minLength: 8,
      maxLength: 72,
    );
    if (pw == null || !mounted) return;
    final p = context.read<ManagersProvider>();
    await _run(() => p.resetPassword(m.id, pw), 'Password updated');
  }

  @override
  Widget build(BuildContext context) {
    final p = context.watch<ManagersProvider>();
    final wide = Breakpoints.isWide(context);
    final q = _query.trim().toLowerCase();
    final list = p.managers
        .where((m) => q.isEmpty || m.name.toLowerCase().contains(q) || m.email.toLowerCase().contains(q) || m.phone.contains(q))
        .toList();

    Widget body;
    if (!p.available) {
      body = const EmptyState(
        icon: Icons.cloud_off_outlined,
        title: 'Needs the live backend',
        message: 'Shop managers are available when the app is connected to the server.',
      );
    } else if (p.state == LoadState.loading && p.managers.isEmpty) {
      body = ListView.separated(
        padding: const EdgeInsets.all(16),
        itemCount: 3,
        separatorBuilder: (context, i) => const SizedBox(height: 12),
        itemBuilder: (context, i) => const SkeletonBox(height: 84, radius: 16),
      );
    } else if (p.state == LoadState.error && p.managers.isEmpty) {
      body = ErrorState(message: p.error ?? 'We could not load managers.', onRetry: p.load);
    } else if (list.isEmpty) {
      body = EmptyState(
        icon: Icons.manage_accounts_outlined,
        title: p.managers.isEmpty ? 'No shop managers yet' : 'No matching managers',
        message: p.managers.isEmpty
            ? 'Add a manager to let them handle complaints and customer chats.'
            : 'Try a different name, email or phone.',
      );
    } else {
      body = RefreshIndicator(
        onRefresh: p.load,
        child: ListView.separated(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.fromLTRB(wide ? 28 : 16, 8, wide ? 28 : 16, 24),
          itemCount: list.length,
          separatorBuilder: (context, i) => const SizedBox(height: 12),
          itemBuilder: (context, i) => _ManagerCard(manager: list[i], onMenu: (c) => _menu(list[i], c)),
        ),
      );
    }

    return Column(
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(wide ? 28 : 16, 8, wide ? 28 : 16, 4),
          child: AppSearchField(
            controller: _search,
            hint: 'Search managers by name, email or phone',
            onChanged: (v) => setState(() => _query = v),
          ),
        ),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: wide ? 20 : 8),
          child: Wrap(
            alignment: WrapAlignment.end,
            children: [
              TextButton.icon(
                onPressed: !p.available ? null : () => showManagerForm(context),
                icon: const Icon(Icons.person_add_alt_1_outlined, size: 18),
                label: const Text('Add manager'),
              ),
              TextButton.icon(
                onPressed: !p.available
                    ? null
                    : () => Navigator.of(context).push(
                          MaterialPageRoute<void>(builder: (_) => const ManagerRolesScreen()),
                        ),
                icon: const Icon(Icons.admin_panel_settings_outlined, size: 18),
                label: const Text('Roles & permissions'),
              ),
              TextButton.icon(
                onPressed: !p.available
                    ? null
                    : () => Navigator.of(context).push(
                          MaterialPageRoute<void>(builder: (_) => const DeletedManagersScreen()),
                        ),
                icon: const Icon(Icons.person_off_outlined, size: 18),
                label: const Text('Deleted managers'),
              ),
            ],
          ),
        ),
        Expanded(child: body),
      ],
    );
  }
}

class _ManagerCard extends StatelessWidget {
  const _ManagerCard({required this.manager, required this.onMenu});

  final ManagerAccount manager;
  final ValueChanged<String> onMenu;

  @override
  Widget build(BuildContext context) {
    final m = manager;
    final muted = Theme.of(context).textTheme.bodySmall?.copyWith(color: AppColors.muted);
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 4, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CircleAvatar(
              radius: 22,
              backgroundColor: AppColors.burgundy.withValues(alpha: 0.12),
              child: Text(
                m.name.isEmpty ? '?' : m.name.trim()[0].toUpperCase(),
                style: const TextStyle(color: AppColors.burgundy, fontWeight: FontWeight.w800),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(m.name, style: const TextStyle(fontWeight: FontWeight.w800)),
                  Text(m.email, style: muted),
                  if (m.phone.isNotEmpty) Text(m.phone, style: muted),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      Pill(label: m.roleName ?? 'No role', color: AppColors.info),
                      Pill(
                        label: m.blocked ? 'Blocked' : 'Active',
                        color: m.blocked ? AppColors.danger : AppColors.success,
                      ),
                    ],
                  ),
                  if (m.blocked && m.blockedAt != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text('Blocked ${formatDateTime(m.blockedAt!)}', style: muted),
                    ),
                ],
              ),
            ),
            PopupMenuButton<String>(
              tooltip: 'Manager actions',
              onSelected: onMenu,
              itemBuilder: (context) => [
                const PopupMenuItem(value: 'edit', child: Text('Edit details')),
                const PopupMenuItem(value: 'role', child: Text('Change role')),
                const PopupMenuItem(value: 'password', child: Text('Reset password')),
                PopupMenuItem(value: m.blocked ? 'unblock' : 'block', child: Text(m.blocked ? 'Unblock' : 'Block')),
                const PopupMenuItem(value: 'delete', child: Text('Delete')),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

