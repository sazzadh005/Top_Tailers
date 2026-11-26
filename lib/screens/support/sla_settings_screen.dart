import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_exception.dart';
import '../../core/theme.dart';
import '../../models/support.dart';
import '../../providers/complaints_provider.dart';
import '../../widgets/common.dart';
import 'support_widgets.dart';

/// Admin: business hours, working days, holidays, timezone and the number of
/// working hours a manager has to act before a complaint auto-escalates.
class SlaSettingsScreen extends StatefulWidget {
  const SlaSettingsScreen({super.key});

  @override
  State<SlaSettingsScreen> createState() => _SlaSettingsScreenState();
}

class _SlaSettingsScreenState extends State<SlaSettingsScreen> {
  SlaSettings? _s;
  String? _error;
  bool _busy = false;

  final _tz = TextEditingController();
  final _start = TextEditingController();
  final _end = TextEditingController();
  final _hours = TextEditingController();
  Set<int> _days = {};

  static const _dayNames = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _tz.dispose();
    _start.dispose();
    _end.dispose();
    _hours.dispose();
    super.dispose();
  }

  void _apply(SlaSettings s) {
    _s = s;
    _tz.text = s.timezone;
    _start.text = s.dayStart;
    _end.text = s.dayEnd;
    _hours.text = '${s.slaHours}';
    _days = {...s.workDays};
  }

  Future<void> _load() async {
    final repo = supportRepo(context);
    if (repo == null) return;
    try {
      final s = await repo.slaSettings();
      if (mounted) setState(() => _apply(s));
    } catch (e) {
      if (mounted) setState(() => _error = errorText(e));
    }
  }

  bool _validTime(String v) => RegExp(r'^([01]\d|2[0-3]):[0-5]\d$').hasMatch(v.trim());

  Future<void> _save() async {
    final repo = supportRepo(context);
    if (repo == null || _busy) return;
    final hours = num.tryParse(_hours.text.trim());
    if (_days.isEmpty) return showAppSnack(context, 'Choose at least one working day.', error: true);
    if (!_validTime(_start.text) || !_validTime(_end.text)) {
      return showAppSnack(context, 'Use 24-hour times like 10:00 and 19:00.', error: true);
    }
    if (_start.text.trim().compareTo(_end.text.trim()) >= 0) {
      return showAppSnack(context, 'The day must end after it starts.', error: true);
    }
    if (hours == null || hours <= 0 || hours > 72) {
      return showAppSnack(context, 'Enter working hours between 0 and 72.', error: true);
    }
    setState(() => _busy = true);
    try {
      final s = await repo.saveSlaSettings(
        timezone: _tz.text.trim(),
        workDays: (_days.toList()..sort()),
        dayStart: _start.text.trim(),
        dayEnd: _end.text.trim(),
        slaHours: hours,
      );
      if (!mounted) return;
      setState(() => _apply(s));
      context.read<ComplaintsProvider>().setSla(s);
      showAppSnack(context, 'Settings saved');
    } catch (e) {
      if (mounted) showAppSnack(context, errorText(e), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addHoliday() async {
    final repo = supportRepo(context);
    if (repo == null) return;
    final d = await showDatePicker(
      context: context,
      initialDate: DateTime.now(),
      firstDate: DateTime.now().subtract(const Duration(days: 30)),
      lastDate: DateTime.now().add(const Duration(days: 730)),
    );
    if (d == null || !mounted) return;
    final label = await promptText(context, title: 'Holiday name', hint: 'e.g. Eid day', minLength: 2, maxLength: 60, confirmLabel: 'Add');
    if (label == null || !mounted) return;
    final day = '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    try {
      final s = await repo.addHoliday(day, label);
      if (mounted) setState(() => _s = s);
    } catch (e) {
      if (mounted) showAppSnack(context, errorText(e), error: true);
    }
  }

  Future<void> _removeHoliday(SlaHoliday h) async {
    final repo = supportRepo(context);
    if (repo == null) return;
    try {
      final s = await repo.removeHoliday(h.day);
      if (mounted) setState(() => _s = s);
    } catch (e) {
      if (mounted) showAppSnack(context, errorText(e), error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = _s;
    return Scaffold(
      appBar: AppBar(title: const Text('Working hours & SLA')),
      body: s == null
          ? (_error != null
              ? ErrorState(message: _error!, onRetry: _load)
              : const Center(child: CircularProgressIndicator()))
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Text(
                  'A new complaint must be acted on by a manager within the working hours below. '
                  'Time outside working hours and on holidays does not count. After that it goes to the admin.',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: AppColors.muted),
                ),
                const SizedBox(height: 16),
                TextField(controller: _tz, decoration: const InputDecoration(labelText: 'Timezone (e.g. Asia/Dhaka)')),
                const SizedBox(height: 12),
                Row(children: [
                  Expanded(child: TextField(controller: _start, decoration: const InputDecoration(labelText: 'Day starts (HH:MM)'))),
                  const SizedBox(width: 12),
                  Expanded(child: TextField(controller: _end, decoration: const InputDecoration(labelText: 'Day ends (HH:MM)'))),
                ]),
                const SizedBox(height: 12),
                TextField(
                  controller: _hours,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'Working hours before escalation'),
                ),
                const SizedBox(height: 16),
                Text('Working days', style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 8),
                Wrap(spacing: 8, children: [
                  for (var i = 1; i <= 7; i++)
                    FilterChip(
                      label: Text(_dayNames[i - 1]),
                      selected: _days.contains(i),
                      onSelected: (v) => setState(() => v ? _days.add(i) : _days.remove(i)),
                    ),
                ]),
                const SizedBox(height: 20),
                PrimaryButton(label: 'Save settings', busy: _busy, onPressed: _save),
                const SizedBox(height: 24),
                Row(children: [
                  Text('Holidays', style: Theme.of(context).textTheme.titleMedium),
                  const Spacer(),
                  TextButton.icon(onPressed: _addHoliday, icon: const Icon(Icons.add, size: 18), label: const Text('Add')),
                ]),
                if (s.holidays.isEmpty)
                  const Text('No holidays set.', style: TextStyle(color: AppColors.muted))
                else
                  for (final h in s.holidays)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(h.label.isEmpty ? h.day : h.label),
                      subtitle: Text(h.day),
                      trailing: IconButton(
                        tooltip: 'Remove holiday',
                        icon: const Icon(Icons.delete_outline, color: AppColors.danger),
                        onPressed: () => _removeHoliday(h),
                      ),
                    ),
              ],
            ),
    );
  }
}
