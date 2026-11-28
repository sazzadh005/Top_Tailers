import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/format.dart';
import '../../core/theme.dart';
import '../../models/support.dart';
import '../../providers/auth_provider.dart';
import '../../providers/complaints_provider.dart';
import '../../providers/load_state.dart';
import '../../widgets/common.dart';
import '../../widgets/ui.dart';
import 'complaint_detail_screen.dart';
import 'complaint_form_screen.dart';
import 'sla_settings_screen.dart';
import 'support_widgets.dart';

/// Complaint queue for the admin and managers. Every manager with the
/// "view complaints" permission sees the same shared pool.
class StaffComplaintsScreen extends StatefulWidget {
  const StaffComplaintsScreen({super.key});

  @override
  State<StaffComplaintsScreen> createState() => _StaffComplaintsScreenState();
}

class _StaffComplaintsScreenState extends State<StaffComplaintsScreen> {
  final TextEditingController _search = TextEditingController();
  String? _status;

  static const _filters = <(String?, String)>[
    (null, 'All'),
    ('open', 'Open'),
    ('in_progress', 'In progress'),
    ('escalated', 'With admin'),
    ('solved', 'Solved'),
    ('closed', 'Closed'),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) context.read<ComplaintsProvider>().loadQueue();
    });
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _reload() =>
      context.read<ComplaintsProvider>().loadQueue(status: _status, search: _search.text);

  @override
  Widget build(BuildContext context) {
    final p = context.watch<ComplaintsProvider>();
    final isAdmin = context.select<AuthProvider, bool>((a) => a.user?.isAdmin ?? false);
    final wide = Breakpoints.isWide(context);

    Widget body;
    if (p.queueState == LoadState.loading && p.queue.isEmpty) {
      body = const Center(child: CircularProgressIndicator());
    } else if (p.queueState == LoadState.error && p.queue.isEmpty) {
      body = ErrorState(message: p.queueError ?? 'We could not load complaints.', onRetry: _reload);
    } else if (p.queue.isEmpty) {
      body = const EmptyState(
        icon: Icons.inbox_outlined,
        title: 'No complaints',
        message: 'Nothing matches this filter.',
      );
    } else {
      body = RefreshIndicator(
        onRefresh: _reload,
        child: ListView.separated(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.fromLTRB(wide ? 28 : 16, 8, wide ? 28 : 16, 24),
          itemCount: p.queue.length,
          separatorBuilder: (context, i) => const SizedBox(height: 12),
          itemBuilder: (context, i) => _QueueCard(complaint: p.queue[i], onClosed: _reload),
        ),
      );
    }

    return Column(
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(wide ? 28 : 16, 8, wide ? 28 : 16, 4),
          child: AppSearchField(
            controller: _search,
            hint: 'Search ticket, subject, customer or phone',
            onChanged: (_) {},
            onSubmitted: (_) => _reload(),
          ),
        ),
        SizedBox(
          height: 48,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.symmetric(horizontal: wide ? 28 : 16, vertical: 6),
            children: [
              for (final f in _filters)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(f.$1 == null ? f.$2 : '${f.$2} (${p.counts[f.$1] ?? 0})'),
                    selected: _status == f.$1,
                    onSelected: (_) {
                      setState(() => _status = f.$1);
                      _reload();
                    },
                  ),
                ),
            ],
          ),
        ),
        if (context.select<AuthProvider, bool>((a) => a.user?.can(Perm.complaintsCreate) ?? false))
          Align(
            alignment: Alignment.centerRight,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: wide ? 20 : 8),
              child: TextButton.icon(
                onPressed: () async {
                  await Navigator.of(context).push(
                    MaterialPageRoute<bool>(builder: (_) => const ComplaintFormScreen(onBehalf: true)),
                  );
                  if (mounted) _reload();
                },
                icon: const Icon(Icons.add_comment_outlined, size: 18),
                label: const Text('New complaint for a customer'),
              ),
            ),
          ),
        if (isAdmin)
          Align(
            alignment: Alignment.centerRight,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: wide ? 20 : 8),
              child: TextButton.icon(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => const SlaSettingsScreen()),
                ),
                icon: const Icon(Icons.schedule_outlined, size: 18),
                label: const Text('Working hours & SLA'),
              ),
            ),
          ),
        Expanded(child: body),
      ],
    );
  }
}

class _QueueCard extends StatelessWidget {
  const _QueueCard({required this.complaint, required this.onClosed});

  final Complaint complaint;
  final Future<void> Function() onClosed;

  @override
  Widget build(BuildContext context) {
    final c = complaint;
    final muted = Theme.of(context).textTheme.bodySmall?.copyWith(color: AppColors.muted);
    return Card(
      child: InkWell(
        onTap: () async {
          await Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => ComplaintDetailScreen(complaintId: c.id)),
          );
          await onClosed();
        },
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Expanded(child: Text(c.ticketNo, style: const TextStyle(fontWeight: FontWeight.w800))),
                ComplaintStatusPill(status: c.status),
              ]),
              const SizedBox(height: 4),
              Text(c.subject),
              const SizedBox(height: 4),
              Text('${c.customerName ?? '-'}  |  ${c.category} - ${c.subcategory}', style: muted),
              Text(
                  'Raised ${formatDateTime(c.createdAt)}'
                  '${c.createdByRole != null && c.createdByRole != 'customer' ? ' by ${c.createdByName ?? 'staff'}' : ''}'
                  '${c.assignedOfficerName == null ? '' : '  |  Officer: ${c.assignedOfficerName}'}',
                  style: muted),
              if (c.slaDueAt != null && !c.isFinished)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('Respond by ${formatDateTime(c.slaDueAt!)}',
                      style: muted?.copyWith(color: AppColors.warning, fontWeight: FontWeight.w700)),
                ),
              if (c.withAdmin && !c.isFinished)
                const Padding(
                  padding: EdgeInsets.only(top: 6),
                  child: Pill(label: 'With admin', color: AppColors.danger),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
