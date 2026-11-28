import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_exception.dart';
import '../../core/csv_export.dart';
import '../../core/format.dart';
import '../../core/theme.dart';
import '../../models/support.dart';
import '../../providers/auth_provider.dart';
import '../../providers/managers_provider.dart';
import '../../widgets/common.dart';
import 'support_widgets.dart';

/// Data export (orders, customers, complaints) and bulk import (product updates, managers).
/// Every action is enforced by the database / Edge Function again; the sections only appear for people who may use them.
class ImportExportScreen extends StatefulWidget {
  const ImportExportScreen({super.key});

  @override
  State<ImportExportScreen> createState() => _ImportExportScreenState();
}

class _ImportExportScreenState extends State<ImportExportScreen> {
  DateTime? _from;
  DateTime? _to;
  String? _orderStatus;
  String? _complaintStatus;
  String? _busy;
  ImportResult? _result;
  String _resultTitle = '';

  static const _orderStatuses = ['pending', 'confirmed', 'processing', 'completed', 'cancelled'];
  static const _complaintStatuses = ['open', 'in_progress', 'escalated', 'solved', 'closed'];

  Future<void> _pick(bool from) async {
    final now = DateTime.now();
    final d = await showDatePicker(
      context: context,
      initialDate: (from ? _from : _to) ?? now,
      firstDate: DateTime(2024),
      lastDate: DateTime(now.year + 1),
    );
    if (d != null && mounted) setState(() => from ? _from = d : _to = d);
  }

  String? _day(DateTime? d) => d == null ? null : '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  String _money(Object? minor) => ((minor is num ? minor : 0) / 100).toStringAsFixed(2);

  Future<void> _export(String kind) async {
    final repo = supportRepo(context);
    if (repo == null || _busy != null) return;
    if (_from != null && _to != null && _from!.isAfter(_to!)) {
      showAppSnack(context, 'The start date must be before the end date.', error: true);
      return;
    }
    setState(() => _busy = kind);
    try {
      final filter = <String, dynamic>{
        if (_from != null) 'from': _day(_from),
        if (_to != null) 'to': _day(_to),
        if (kind == 'orders' && _orderStatus != null) 'status': _orderStatus,
        if (kind == 'complaints' && _complaintStatus != null) 'status': _complaintStatus,
      };
      final r = await repo.exportData(kind, filter);
      final (header, keys) = switch (kind) {
        'orders' => (
            ['Reference', 'Date', 'Customer', 'Phone', 'Address', 'Status', 'Subtotal', 'Discount', 'Delivery', 'Total', 'Payment method', 'Payment status'],
            ['reference', 'date', 'customer', 'phone', 'address', 'status', 'subtotalMinor', 'discountMinor', 'deliveryMinor', 'totalMinor', 'paymentMethod', 'paymentStatus']
          ),
        'customers' => (
            ['Name', 'Email', 'Phone', 'Address', 'Joined', 'Status', 'Orders', 'Lifetime spending'],
            ['name', 'email', 'phone', 'address', 'joined', 'status', 'orders', 'lifetimeSpendingMinor']
          ),
        _ => (
            ['Ticket', 'Customer', 'Phone', 'Category', 'Subcategory', 'Subject', 'Status', 'Raised', 'Incident', 'Closed', 'Officer', 'Raised by', 'Raised by role'],
            ['ticket', 'customer', 'phone', 'category', 'subcategory', 'subject', 'status', 'raised', 'incident', 'closed', 'officer', 'raisedBy', 'raisedByRole']
          ),
      };
      final csv = buildCsv(header, [
        for (final row in r.rows)
          [for (final k in keys) k.endsWith('Minor') || k == 'lifetimeSpendingMinor' ? _money(row[k]) : row[k] ?? ''],
      ]);
      if (!mounted) return;
      if (r.rows.isEmpty) {
        showAppSnack(context, 'Nothing matches these filters.');
      } else {
        await deliverCsv(context, '$kind-export.csv', csv, truncated: r.truncated);
      }
    } catch (e) {
      if (mounted) showAppSnack(context, errorText(e), error: true);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _template(String name, List<String> header, List<List<String>> sample) =>
      deliverCsv(context, '$name-template.csv', buildCsv(header, sample));

  /// Import List: the admin pastes the CSV (there is no file-picker plugin in this app).
  Future<void> _import({required bool managers}) async {
    final repo = supportRepo(context);
    if (repo == null || _busy != null) return;
    final text = await _askCsv(managers ? 'Import managers' : 'Import product updates');
    if (text == null || !mounted) return;
    setState(() => _busy = 'import');
    try {
      final ImportResult r;
      if (managers) {
        final roles = context.read<ManagersProvider>().roles;
        final recs = csvRecords(parseCsv(text), ['name', 'email', 'password', 'role']);
        final payload = <Map<String, String>>[];
        final pre = <({int row, String message})>[];
        for (var i = 0; i < recs.length; i++) {
          final role = roles.where((x) => x.name.toLowerCase() == recs[i]['role']!.toLowerCase());
          if (role.isEmpty) pre.add((row: i + 2, message: 'Unknown role "${recs[i]['role']}".'));
          payload.add({...recs[i], 'roleId': role.isEmpty ? '' : role.first.id});
        }
        r = pre.isNotEmpty ? ImportResult(ok: false, errors: pre, count: 0) : await repo.importManagers(payload);
        if (r.ok) context.read<ManagersProvider>().load();
      } else {
        final recs = csvRecords(parseCsv(text), ['code']);
        r = await repo.importProducts([
          for (final x in recs)
            {
              'code': x['code'] ?? '',
              'price': x['price'] ?? '',
              'availability': x['availability'] ?? '',
              'discountKind': x['discountkind'] ?? x['discount_kind'] ?? '',
              'discountValue': x['discountvalue'] ?? x['discount_value'] ?? '',
            },
        ]);
      }
      if (mounted) {
        setState(() {
          _result = r;
          _resultTitle = managers ? 'Manager import' : 'Product import';
        });
      }
    } on FormatException catch (e) {
      if (mounted) showAppSnack(context, e.message, error: true);
    } catch (e) {
      if (mounted) showAppSnack(context, errorText(e), error: true);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<String?> _askCsv(String title) {
    final c = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 520,
          child: TextField(
            controller: c,
            minLines: 8,
            maxLines: 14,
            decoration: const InputDecoration(
              hintText: 'Paste the CSV here, header row first.\nUse "Download template" for the columns.',
              border: OutlineInputBorder(),
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(c.text), child: const Text('Import')),
        ],
      ),
    ).whenComplete(c.dispose);
  }

  Widget _statusDropdown(String label, List<String> values, String? value, ValueChanged<String?> on) => DropdownButton<String?>(
        value: value,
        hint: Text(label),
        items: [
          DropdownMenuItem<String?>(value: null, child: Text(label)),
          for (final v in values) DropdownMenuItem<String?>(value: v, child: Text(v.replaceAll('_', ' '))),
        ],
        onChanged: on,
      );

  @override
  Widget build(BuildContext context) {
    final user = context.watch<AuthProvider>().user;
    final canExport = user?.can('reports.export') ?? false;
    final canProducts = user?.can('products.import') ?? false;
    final isAdmin = user?.isAdmin ?? false;
    final r = _result;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (canExport)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Export', style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 8),
                  Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                    OutlinedButton.icon(
                      onPressed: () => _pick(true),
                      icon: const Icon(Icons.event_outlined),
                      label: Text(_from == null ? 'From date' : formatShortDate(_from!)),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _pick(false),
                      icon: const Icon(Icons.event_outlined),
                      label: Text(_to == null ? 'To date' : formatShortDate(_to!)),
                    ),
                    _statusDropdown('Any order status', _orderStatuses, _orderStatus, (v) => setState(() => _orderStatus = v)),
                    _statusDropdown('Any complaint status', _complaintStatuses, _complaintStatus, (v) => setState(() => _complaintStatus = v)),
                  ]),
                  const SizedBox(height: 8),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    for (final k in const ['orders', 'customers', 'complaints'])
                      FilledButton.tonalIcon(
                        onPressed: _busy != null ? null : () => _export(k),
                        icon: _busy == k
                            ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                            : const Icon(Icons.download_outlined),
                        label: Text('Export $k'),
                      ),
                  ]),
                  const SizedBox(height: 6),
                  const Text('Order status applies to orders, complaint status to complaints; dates filter all three. Chat exports are in Chat reports.',
                      style: TextStyle(color: AppColors.muted)),
                ],
              ),
            ),
          ),
        if (canProducts) ...[
          const SizedBox(height: 12),
          _importCard(
            title: 'Update products in bulk',
            help: 'Columns: code (required, must exist), price (taka), availability (yes/no), discountKind (percent/fixed/none), discountValue. '
                'Leave a cell empty to keep the current value. Nothing is changed unless every row is valid.',
            onTemplate: () => _template(
              'products',
              ['code', 'price', 'availability', 'discountKind', 'discountValue'],
              [['COT-001', '450.00', 'yes', 'percent', '10'], ['SLK-002', '', 'no', 'none', '']],
            ),
            onImport: () => _import(managers: false),
          ),
        ],
        if (isAdmin) ...[
          const SizedBox(height: 12),
          _importCard(
            title: 'Import managers',
            help: 'Columns: name, email, phone, password (8+ characters), role (an existing role name). '
                'Accounts are created only if every row is valid; if one fails, none are kept.',
            onTemplate: () => _template(
              'managers',
              ['name', 'email', 'phone', 'password', 'role'],
              [['Anika Rahman', 'anika@example.com', '01712345678', 'ChangeMe#2026', 'Customer Service Agent']],
            ),
            onImport: () => _import(managers: true),
          ),
        ],
        if (r != null) ...[
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    r.ok ? '$_resultTitle succeeded: ${r.count} row(s) applied.' : '$_resultTitle failed. Nothing was changed.',
                    style: TextStyle(fontWeight: FontWeight.w800, color: r.ok ? AppColors.success : AppColors.danger),
                  ),
                  for (final e in r.errors.take(50)) Text('Row ${e.row}: ${e.message}'),
                  if (r.errors.length > 50) Text('... and ${r.errors.length - 50} more.'),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _importCard({required String title, required String help, required VoidCallback onTemplate, required VoidCallback onImport}) => Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 4),
              Text(help, style: const TextStyle(color: AppColors.muted)),
              const SizedBox(height: 8),
              Wrap(spacing: 8, children: [
                OutlinedButton.icon(onPressed: onTemplate, icon: const Icon(Icons.description_outlined), label: const Text('Download template')),
                FilledButton.icon(
                  onPressed: _busy != null ? null : onImport,
                  icon: _busy == 'import'
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.upload_outlined),
                  label: const Text('Import list'),
                ),
              ]),
            ],
          ),
        ),
      );
}
