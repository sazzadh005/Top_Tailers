import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_exception.dart';
import '../../core/theme.dart';
import '../../models/support.dart';
import '../../providers/managers_provider.dart';
import '../../widgets/common.dart';

/// Create and edit manager roles: each role is a named set of permissions.
/// System roles can be edited by their permissions but not deleted; a role
/// still in use cannot be deleted (the server enforces both).
class ManagerRolesScreen extends StatelessWidget {
  const ManagerRolesScreen({super.key});

  Future<void> _edit(BuildContext context, ManagerRole? role) async {
    final p = context.read<ManagersProvider>();
    final result = await showModalBottomSheet<_RoleDraft>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _RoleSheet(role: role, permissions: p.permissions),
    );
    if (result == null || !context.mounted) return;
    try {
      await p.saveRole(
        id: role?.id,
        name: result.name,
        description: result.description,
        permissions: result.permissions,
      );
      if (context.mounted) showAppSnack(context, 'Role saved');
    } catch (e) {
      if (context.mounted) showAppSnack(context, errorText(e), error: true);
    }
  }

  Future<void> _delete(BuildContext context, ManagerRole role) async {
    final ok = await confirmDialog(
      context,
      title: 'Delete "${role.name}"?',
      message: 'A role that managers still use cannot be deleted.',
      confirmLabel: 'Delete',
      destructive: true,
    );
    if (!ok || !context.mounted) return;
    try {
      await context.read<ManagersProvider>().deleteRole(role.id);
      if (context.mounted) showAppSnack(context, 'Role deleted');
    } catch (e) {
      if (context.mounted) showAppSnack(context, errorText(e), error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.watch<ManagersProvider>();
    final labels = {for (final x in p.permissions) x.key: x.label};
    return Scaffold(
      appBar: AppBar(title: const Text('Roles & permissions')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _edit(context, null),
        icon: const Icon(Icons.add),
        label: const Text('New role'),
      ),
      body: p.roles.isEmpty
          ? const EmptyState(
              icon: Icons.admin_panel_settings_outlined,
              title: 'No roles',
              message: 'Create a role to give managers permissions.',
            )
          : ListView.separated(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
              itemCount: p.roles.length,
              separatorBuilder: (context, i) => const SizedBox(height: 12),
              itemBuilder: (context, i) {
                final r = p.roles[i];
                return Card(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(children: [
                                Flexible(child: Text(r.name, style: const TextStyle(fontWeight: FontWeight.w800))),
                                if (r.isSystem) ...[const SizedBox(width: 8), const Pill(label: 'Built-in', color: AppColors.muted)],
                              ]),
                              if (r.description.isNotEmpty)
                                Text(r.description,
                                    style: Theme.of(context).textTheme.bodySmall?.copyWith(color: AppColors.muted)),
                              const SizedBox(height: 6),
                              Wrap(spacing: 6, runSpacing: 4, children: [
                                for (final k in r.permissions)
                                  Pill(label: labels[k] ?? k, color: AppColors.info),
                                Pill(label: '${r.managerCount} manager${r.managerCount == 1 ? '' : 's'}', color: AppColors.success),
                              ]),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: 'Edit role',
                          icon: const Icon(Icons.edit_outlined),
                          onPressed: () => _edit(context, r),
                        ),
                        if (!r.isSystem)
                          IconButton(
                            tooltip: 'Delete role',
                            icon: const Icon(Icons.delete_outline, color: AppColors.danger),
                            onPressed: () => _delete(context, r),
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
    );
  }
}

class _RoleDraft {
  const _RoleDraft(this.name, this.description, this.permissions);

  final String name;
  final String description;
  final List<String> permissions;
}

class _RoleSheet extends StatefulWidget {
  const _RoleSheet({required this.role, required this.permissions});

  final ManagerRole? role;
  final List<PermissionInfo> permissions;

  @override
  State<_RoleSheet> createState() => _RoleSheetState();
}

class _RoleSheetState extends State<_RoleSheet> {
  final _key = GlobalKey<FormState>();
  late final TextEditingController _name = TextEditingController(text: widget.role?.name);
  late final TextEditingController _desc = TextEditingController(text: widget.role?.description);
  late final Set<String> _selected = {...?widget.role?.permissions};

  @override
  void dispose() {
    _name.dispose();
    _desc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 4, 20, 20 + MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        child: Form(
          key: _key,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(widget.role == null ? 'New role' : 'Edit role', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 14),
              TextFormField(
                controller: _name,
                decoration: const InputDecoration(labelText: 'Role name'),
                validator: (v) => (v ?? '').trim().length < 2 ? 'Enter a role name.' : null,
              ),
              const SizedBox(height: 12),
              TextFormField(controller: _desc, decoration: const InputDecoration(labelText: 'Description (optional)')),
              const SizedBox(height: 8),
              for (final x in widget.permissions)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _selected.contains(x.key),
                  title: Text(x.label),
                  subtitle: x.description.isEmpty ? null : Text(x.description),
                  onChanged: (v) => setState(() => v == true ? _selected.add(x.key) : _selected.remove(x.key)),
                ),
              const SizedBox(height: 12),
              PrimaryButton(
                label: 'Save role',
                onPressed: () {
                  if (!_key.currentState!.validate()) return;
                  Navigator.of(context).pop(_RoleDraft(_name.text.trim(), _desc.text.trim(), _selected.toList()));
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}
