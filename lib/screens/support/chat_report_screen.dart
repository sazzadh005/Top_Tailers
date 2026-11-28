import 'package:flutter/material.dart';

import '../../core/app_exception.dart';
import '../../core/csv_export.dart';
import '../../core/format.dart';
import '../../core/theme.dart';
import '../../models/support.dart';
import '../../widgets/common.dart';
import 'support_widgets.dart';

/// Admin-only reporting over closed chats: date range, search, duration, termination reason, export.
/// The database refuses the underlying RPCs to anybody who is not the admin.
class ChatReportScreen extends StatefulWidget {
  const ChatReportScreen({super.key});

  @override
  State<ChatReportScreen> createState() => _ChatReportScreenState();
}

class _ChatReportScreenState extends State<ChatReportScreen> {
  static const _reasons = {
    'customer': 'Closed by customer',
    'officer': 'Closed by officer',
    'admin': 'Closed by admin',
    'inactivity': 'Inactivity timeout',
  };
  static const _pageSize = 50;

  final TextEditingController _search = TextEditingController();
  final TextEditingController _minMin = TextEditingController();
  final TextEditingController _maxMin = TextEditingController();
  DateTime? _from;
  DateTime? _to;
  String? _reason;

  ChatReportPage? _page;
  final List<ChatReportRow> _rows = [];
  bool _loading = true;
  bool _more = false;
  bool _exporting = false;
  String? _error;
  int _inactivity = 180;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _load();
      _loadSettings();
    });
  }

  @override
  void dispose() {
    _search.dispose();
    _minMin.dispose();
    _maxMin.dispose();
    super.dispose();
  }

  int? _minutesToSeconds(TextEditingController c) {
    final v = int.tryParse(c.text.trim());
    return v == null ? null : v * 60;
  }

  ChatReportFilter get _filter => ChatReportFilter(
        from: _from,
        to: _to,
        search: _search.text,
        reason: _reason,
        minSeconds: _minutesToSeconds(_minMin),
        maxSeconds: _minutesToSeconds(_maxMin),
      );

  Future<void> _loadSettings() async {
    final repo = supportRepo(context);
    if (repo == null) return;
    try {
      final s = await repo.adminChatInactivitySeconds();
      if (mounted) setState(() => _inactivity = s);
    } catch (_) {}
  }

  Future<void> _load({bool append = false}) async {
    final repo = supportRepo(context);
    if (repo == null) {
      setState(() {
        _loading = false;
        _error = 'Reports need the live backend.';
      });
      return;
    }
    if (_from != null && _to != null && _from!.isAfter(_to!)) {
      showAppSnack(context, 'The start date must be before the end date.', error: true);
      return;
    }
    setState(() {
      if (append) {
        _more = true;
      } else {
        _loading = true;
        _error = null;
      }
    });
    try {
      final page = await repo.adminChatReport(_filter, limit: _pageSize, offset: append ? _rows.length : 0);
      if (!mounted) return;
      setState(() {
        _page = page;
        if (!append) _rows.clear();
        _rows.addAll(page.items);
        _loading = false;
        _more = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = errorText(e);
        _loading = false;
        _more = false;
      });
    }
  }

  Future<void> _pick(bool from) async {
    final now = DateTime.now();
    final d = await showDatePicker(
      context: context,
      initialDate: (from ? _from : _to) ?? now,
      firstDate: DateTime(2024),
      lastDate: DateTime(now.year + 1),
    );
    if (d == null || !mounted) return;
    setState(() => from ? _from = d : _to = d);
  }

  Future<void> _export() async {
    final repo = supportRepo(context);
    if (repo == null || _exporting) return;
    setState(() => _exporting = true);
    try {
      final all = await repo.adminChatExport(_filter);
      final csv = buildCsv(
        ['Chat ID', 'Customer', 'Email', 'Phone', 'Officer', 'Started', 'Closed', 'Duration (s)', 'Messages', 'Termination reason', 'Closed by'],
        [
          for (final r in all.items)
            [
              r.id, r.customerName, r.customerEmail, r.customerPhone, r.officerName ?? '',
              r.startedAt.toIso8601String(), r.closedAt.toIso8601String(), r.durationSeconds, r.messageCount,
              _reasons[r.closeReason] ?? r.closeReason, r.closedByName ?? (r.closeReason == 'inactivity' ? 'System' : ''),
            ],
        ],
      );
      if (mounted) await deliverCsv(context, 'chat-report.csv', csv, truncated: all.truncated);
    } catch (e) {
      if (mounted) showAppSnack(context, errorText(e), error: true);
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _editInactivity() async {
    final repo = supportRepo(context);
    if (repo == null) return;
    final v = await promptText(
      context,
      title: 'Inactivity timeout (seconds)',
      hint: 'Between 30 and 3600. Chats close when customer AND officer are idle this long.',
      initial: '$_inactivity',
      confirmLabel: 'Save',
      minLength: 2,
      maxLength: 4,
    );
    final n = int.tryParse(v ?? '');
    if (n == null || !mounted) return;
    try {
      final saved = await repo.adminSetChatInactivity(n);
      if (mounted) {
        setState(() => _inactivity = saved);
        showAppSnack(context, 'Timeout set to $saved seconds');
      }
    } catch (e) {
      if (mounted) showAppSnack(context, errorText(e), error: true);
    }
  }

  String _dur(int s) => s >= 3600 ? '${s ~/ 3600}h ${(s % 3600) ~/ 60}m' : s >= 60 ? '${s ~/ 60}m ${s % 60}s' : '${s}s';

  @override
  Widget build(BuildContext context) {
    final page = _page;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: _search,
                  decoration: const InputDecoration(
                    labelText: 'Search customer name, email, phone or officer',
                    prefixIcon: Icon(Icons.search),
                  ),
                  onSubmitted: (_) => _load(),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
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
                    SizedBox(
                      width: 120,
                      child: TextField(
                        controller: _minMin,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(labelText: 'Min minutes'),
                      ),
                    ),
                    SizedBox(
                      width: 120,
                      child: TextField(
                        controller: _maxMin,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(labelText: 'Max minutes'),
                      ),
                    ),
                    DropdownButton<String?>(
                      value: _reason,
                      hint: const Text('Any reason'),
                      items: [
                        const DropdownMenuItem<String?>(value: null, child: Text('Any reason')),
                        for (final e in _reasons.entries) DropdownMenuItem<String?>(value: e.key, child: Text(e.value)),
                      ],
                      onChanged: (v) => setState(() => _reason = v),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    FilledButton.icon(onPressed: _load, icon: const Icon(Icons.filter_alt_outlined), label: const Text('Apply')),
                    TextButton(
                      onPressed: () {
                        setState(() {
                          _from = null;
                          _to = null;
                          _reason = null;
                          _search.clear();
                          _minMin.clear();
                          _maxMin.clear();
                        });
                        _load();
                      },
                      child: const Text('Clear'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _exporting ? null : _export,
                      icon: _exporting
                          ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.download_outlined),
                      label: const Text('Export CSV'),
                    ),
                    TextButton.icon(
                      onPressed: _editInactivity,
                      icon: const Icon(Icons.timer_outlined),
                      label: Text('Timeout: ${_inactivity}s'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        if (_loading)
          const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
        else if (_error != null)
          ErrorState(message: _error!, onRetry: _load)
        else if (page != null) ...[
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              Pill(label: '${page.total} chats', color: AppColors.burgundy),
              Pill(label: 'Avg ${_dur(page.avgDurationSeconds)}', color: AppColors.muted),
              Pill(label: '${page.totalMessages} messages', color: AppColors.muted),
              for (final e in page.byReason.entries) Pill(label: '${_reasons[e.key] ?? e.key}: ${e.value}', color: AppColors.muted),
            ],
          ),
          const SizedBox(height: 8),
          if (_rows.isEmpty)
            const EmptyState(icon: Icons.history, title: 'No chats match', message: 'Change the filters to see more.')
          else
            for (final r in _rows)
              Card(
                child: ListTile(
                  title: Text(r.customerName.isEmpty ? 'Customer' : r.customerName,
                      style: const TextStyle(fontWeight: FontWeight.w700)),
                  subtitle: Text(
                    '${formatDateTime(r.startedAt)} to ${formatDateTime(r.closedAt)}\n'
                    '${_dur(r.durationSeconds)} - ${r.messageCount} messages - ${_reasons[r.closeReason] ?? r.closeReason}'
                    '${r.officerName == null ? '' : ' - ${r.officerName}'}',
                    style: const TextStyle(color: AppColors.muted),
                  ),
                  isThreeLine: true,
                ),
              ),
          if (_rows.length < page.total)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Center(
                child: OutlinedButton(
                  onPressed: _more ? null : () => _load(append: true),
                  child: Text(_more ? 'Loading...' : 'Load more'),
                ),
              ),
            ),
        ],
      ],
    );
  }
}
