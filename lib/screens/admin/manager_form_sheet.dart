import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_exception.dart';
import '../../models/support.dart';
import '../../providers/managers_provider.dart';
import '../../widgets/common.dart';

/// Create (no [existing]) or edit a Shop Manager. Creating needs an email,
/// a starting password and a role; the server creates the sign-in and
/// refuses to leave a half-created account behind.
Future<void> showManagerForm(BuildContext context, {ManagerAccount? existing}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => ChangeNotifierProvider<ManagersProvider>.value(
      value: context.read<ManagersProvider>(),
      child: _ManagerForm(existing: existing),
    ),
  );
}

class _ManagerForm extends StatefulWidget {
  const _ManagerForm({this.existing});

  final ManagerAccount? existing;

  @override
  State<_ManagerForm> createState() => _ManagerFormState();
}

class _ManagerFormState extends State<_ManagerForm> {
  final _key = GlobalKey<FormState>();
  late final TextEditingController _name = TextEditingController(text: widget.existing?.name);
  late final TextEditingController _email = TextEditingController(text: widget.existing?.email);
  late final TextEditingController _phone = TextEditingController(text: widget.existing?.phone);
  final TextEditingController _password = TextEditingController();
  String? _roleId;
  bool _busy = false;
  bool _showPw = false;

  bool get _isEdit => widget.existing != null;

  @override
  void initState() {
    super.initState();
    final roles = context.read<ManagersProvider>().roles;
    _roleId = widget.existing?.roleId ?? (roles.isEmpty ? null : roles.first.id);
  }

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    _phone.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy || !_key.currentState!.validate()) return;
    setState(() => _busy = true);
    final p = context.read<ManagersProvider>();
    final navigator = Navigator.of(context);
    try {
      if (_isEdit) {
        await p.update(widget.existing!.id, name: _name.text.trim(), phone: _phone.text.trim());
      } else {
        await p.create(
          name: _name.text.trim(),
          email: _email.text.trim(),
          phone: _phone.text.trim(),
          password: _password.text,
          roleId: _roleId!,
        );
      }
      if (!mounted) return;
      showAppSnack(context, _isEdit ? 'Manager updated' : 'Manager created');
      navigator.pop();
    } catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        showAppSnack(context, errorText(e), error: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final roles = context.watch<ManagersProvider>().roles;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 4, 20, 20 + MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        child: Form(
          key: _key,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(_isEdit ? 'Edit manager' : 'Add shop manager',
                  style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 14),
              TextFormField(
                controller: _name,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Full name'),
                validator: (v) {
                  final t = (v ?? '').trim();
                  return t.length < 2 || t.length > 80 ? 'Enter the manager\'s name.' : null;
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _email,
                enabled: !_isEdit,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(labelText: 'Email'),
                validator: (v) => RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]{2,}$').hasMatch((v ?? '').trim())
                    ? null
                    : 'Enter a valid email address.',
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _phone,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(labelText: 'Phone (optional)'),
              ),
              if (!_isEdit) ...[
                const SizedBox(height: 12),
                TextFormField(
                  controller: _password,
                  obscureText: !_showPw,
                  decoration: InputDecoration(
                    labelText: 'Starting password',
                    suffixIcon: IconButton(
                      tooltip: _showPw ? 'Hide password' : 'Show password',
                      icon: Icon(_showPw ? Icons.visibility_off_outlined : Icons.visibility_outlined),
                      onPressed: () => setState(() => _showPw = !_showPw),
                    ),
                  ),
                  validator: (v) => (v ?? '').length < 8 || (v ?? '').length > 72
                      ? 'Use 8 to 72 characters.'
                      : null,
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  value: _roleId,
                  decoration: const InputDecoration(labelText: 'Role'),
                  items: [for (final r in roles) DropdownMenuItem(value: r.id, child: Text(r.name))],
                  onChanged: (v) => setState(() => _roleId = v),
                  validator: (v) => v == null ? 'Choose a role.' : null,
                ),
              ],
              const SizedBox(height: 18),
              PrimaryButton(label: _isEdit ? 'Save changes' : 'Create manager', busy: _busy, onPressed: _save),
            ],
          ),
        ),
      ),
    );
  }
}
