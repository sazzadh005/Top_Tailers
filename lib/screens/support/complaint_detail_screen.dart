import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_exception.dart';
import '../../core/format.dart';
import '../../core/theme.dart';
import '../../models/app_user.dart';
import '../../models/support.dart';
import '../../providers/auth_provider.dart';
import '../../providers/complaints_provider.dart';
import '../../widgets/common.dart';
import 'support_widgets.dart';

/// One complaint, for the customer who raised it and for staff.
///
/// What is shown is decided by the server: customers are only ever sent the
/// external conversation; internal comments (and the internal timeline) arrive
/// only for the admin and managers with the internal-notes permission.
class ComplaintDetailScreen extends StatefulWidget {
  const ComplaintDetailScreen({super.key, required this.complaintId});

  final String complaintId;

  @override
  State<ComplaintDetailScreen> createState() => _ComplaintDetailScreenState();
}

class _ComplaintDetailScreenState extends State<ComplaintDetailScreen> {
  ComplaintDetail? _d;
  String? _error;
  bool _loading = true;
  bool _busy = false;
  bool _internal = false;
  final TextEditingController _text = TextEditingController();
  final List<PendingUpload> _uploads = [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _load({bool quiet = false}) async {
    final repo = supportRepo(context);
    if (repo == null) return;
    if (!quiet) setState(() => _loading = true);
    try {
      final d = await repo.complaint(widget.complaintId);
      if (!mounted) return;
      setState(() {
        _d = d;
        _error = null;
        _loading = false;
        if (!d.canInternal) _internal = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = errorText(e);
        _loading = false;
      });
    }
  }

  Future<void> _guard(Future<void> Function() action, {String? done}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
      if (!mounted) return;
      if (done != null) showAppSnack(context, done);
      await _load(quiet: true);
      if (mounted && (context.read<AuthProvider>().user?.isStaff ?? false)) {
        context.read<ComplaintsProvider>().refreshQueue();
      }
    } catch (e) {
      if (mounted) showAppSnack(context, errorText(e), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addPhoto() async {
    final repo = supportRepo(context);
    if (repo == null) return;
    if (_uploads.length >= 5) {
      showAppSnack(context, 'You can attach up to 5 photos at a time.', error: true);
      return;
    }
    final p = await pickComplaintImage(context, repo);
    if (p == null || !mounted) return;
    setState(() => _uploads.add(p));
    p.future.then<void>((_) {
      if (mounted) setState(() {});
    }, onError: (_) {
      if (mounted) {
        setState(() {});
        showAppSnack(context, p.error ?? 'A photo could not be uploaded.', error: true);
      }
    });
  }

  Future<void> _send() async {
    final repo = supportRepo(context);
    if (repo == null) return;
    final body = _text.text.trim();
    if (body.isEmpty && _uploads.isEmpty) return;
    await _guard(() async {
      final files = await collectUploads(_uploads);
      if (body.isEmpty) {
        await repo.addComplaintAttachments(widget.complaintId, files, internal: _internal);
      } else {
        await repo.addComplaintComment(widget.complaintId, body, internal: _internal, attachments: files);
      }
      if (mounted) {
        _text.clear();
        setState(_uploads.clear);
      }
    });
  }

  Future<void> _resolve({required bool close}) async {
    final repo = supportRepo(context);
    if (repo == null) return;
    final solution = await promptText(
      context,
      title: close ? 'Close this complaint' : 'Mark as solved',
      hint: 'Describe the solution',
      confirmLabel: close ? 'Close' : 'Mark solved',
      minLength: 5,
      maxLength: 1000,
    );
    if (solution == null || !mounted) return;
    await _guard(
      () => repo.resolveComplaint(widget.complaintId, close: close, solution: solution),
      done: close ? 'Complaint closed' : 'Complaint marked solved',
    );
  }

  Future<void> _escalate() async {
    final repo = supportRepo(context);
    if (repo == null) return;
    final note = await promptText(
      context,
      title: 'Escalate to Admin',
      hint: 'Explain why (internal note, the customer cannot see it)',
      confirmLabel: 'Escalate',
      minLength: 5,
    );
    if (note == null || !mounted) return;
    await _guard(() => repo.escalateComplaint(widget.complaintId, note), done: 'Escalated to the admin');
  }

  Future<void> _returnToManagers() async {
    final repo = supportRepo(context);
    if (repo == null) return;
    final note = await promptText(
      context,
      title: 'Return to managers',
      hint: 'Note for the managers (internal)',
      confirmLabel: 'Return',
      minLength: 3,
    );
    if (note == null || !mounted) return;
    await _guard(() => repo.returnComplaintToManagers(widget.complaintId, note), done: 'Returned to managers');
  }

  @override
  Widget build(BuildContext context) {
    final user = context.watch<AuthProvider>().user;
    final staff = user?.isStaff ?? false;
    Widget body;
    final d = _d;
    if (_loading && d == null) {
      body = const Center(child: CircularProgressIndicator());
    } else if (d == null) {
      body = ErrorState(message: _error ?? 'We could not load this complaint.', onRetry: _load);
    } else {
      body = _content(d, staff, user);
    }
    return Scaffold(
      appBar: AppBar(title: Text(d?.complaint.ticketNo ?? 'Complaint')),
      body: body,
    );
  }

  Widget _content(ComplaintDetail d, bool staff, AppUser? user) {
    final c = d.complaint;
    final muted = Theme.of(context).textTheme.bodySmall?.copyWith(color: AppColors.muted);
    final canCompose = staff ? d.canAct : c.status != ComplaintStatus.closed;
    final isAdmin = user?.isAdmin ?? false;
    final headerAttachments = d.attachments.where((a) => !d.comments.any((m) => m.attachments.any((x) => x.id == a.id))).toList();

    return Column(
      children: [
        Expanded(
          child: RefreshIndicator(
            onRefresh: () => _load(quiet: true),
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(16),
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [
                          Expanded(child: Text(c.subject, style: Theme.of(context).textTheme.titleMedium)),
                          ComplaintStatusPill(status: c.status),
                        ]),
                        const SizedBox(height: 6),
                        Text('${c.category} - ${c.subcategory}', style: muted),
                        const SizedBox(height: 12),
                        Text(c.description),
                        const SizedBox(height: 12),
                        InfoRow(icon: Icons.event_outlined, label: 'Happened', value: formatDateTime(c.incidentAt)),
                        InfoRow(icon: Icons.schedule_outlined, label: 'Raised', value: formatDateTime(c.createdAt)),
                        if (staff) ...[
                          InfoRow(icon: Icons.person_outline, label: 'Customer', value: c.customerName ?? '-'),
                          if ((c.customerPhone ?? '').isNotEmpty)
                            InfoRow(icon: Icons.phone_outlined, label: 'Phone', value: c.customerPhone!),
                          InfoRow(
                            icon: Icons.account_tree_outlined,
                            label: 'Handled by',
                            value: c.withAdmin ? 'Admin' : 'Shop managers',
                          ),
                          if (c.slaDueAt != null)
                            InfoRow(
                              icon: Icons.timer_outlined,
                              label: 'Respond by (working hours)',
                              value: formatDateTime(c.slaDueAt!),
                            ),
                          if (c.escalationReason != null)
                            InfoRow(
                              icon: Icons.priority_high,
                              label: 'Escalated',
                              value: c.escalationReason == 'sla'
                                  ? 'Automatically: not handled within the working-hours limit'
                                  : c.escalationReason == 'no_manager'
                                      ? 'Automatically: no manager was available'
                                      : 'By a manager',
                            ),
                        ],
                        if (c.resolution != null && c.resolution!.isNotEmpty) ...[
                          const Divider(height: 24),
                          Text('Solution', style: Theme.of(context).textTheme.titleSmall),
                          const SizedBox(height: 4),
                          Text(c.resolution!),
                        ],
                        if (headerAttachments.isNotEmpty) ...[
                          const SizedBox(height: 12),
                          AttachmentGrid(attachments: headerAttachments),
                        ],
                      ],
                    ),
                  ),
                ),
                if (staff && (d.canAct || d.canEscalate || (isAdmin && c.withAdmin && !c.isFinished))) ...[
                  const SizedBox(height: 12),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    if (d.canAct && c.status != ComplaintStatus.closed)
                      FilledButton.icon(
                        style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
                        onPressed: _busy ? null : () => _resolve(close: false),
                        icon: const Icon(Icons.check_circle_outline, size: 18),
                        label: const Text('Mark solved'),
                      ),
                    if (d.canAct && c.status != ComplaintStatus.closed)
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44)),
                        onPressed: _busy ? null : () => _resolve(close: true),
                        icon: const Icon(Icons.lock_outline, size: 18),
                        label: const Text('Close'),
                      ),
                    if (d.canEscalate)
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 44),
                          foregroundColor: AppColors.danger,
                          side: const BorderSide(color: AppColors.danger),
                        ),
                        onPressed: _busy ? null : _escalate,
                        icon: const Icon(Icons.arrow_upward, size: 18),
                        label: const Text('Escalate to Admin'),
                      ),
                    if (isAdmin && c.withAdmin && !c.isFinished)
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44)),
                        onPressed: _busy ? null : _returnToManagers,
                        icon: const Icon(Icons.undo, size: 18),
                        label: const Text('Return to managers'),
                      ),
                  ]),
                ],
                const SizedBox(height: 20),
                Text('Conversation', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                if (d.comments.isEmpty)
                  Text('No updates yet.', style: muted)
                else
                  for (final m in d.comments) _CommentTile(comment: m),
                if (d.events.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Text('Timeline', style: Theme.of(context).textTheme.titleSmall),
                  const SizedBox(height: 6),
                  for (final e in d.events)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        '${formatDateTime(e.createdAt)}  -  ${_eventText(e)}',
                        style: muted,
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
        if (canCompose) _composer(d),
      ],
    );
  }

  String _eventText(ComplaintEvent e) {
    final to = e.toStatus == null ? null : complaintStatusLabel(complaintStatusFrom(e.toStatus!));
    final base = switch (e.kind) {
      'created' => 'Complaint raised',
      'escalated' => 'Passed to the admin',
      'returned' => 'Returned to managers',
      'solved' => 'Marked solved',
      'closed' => 'Closed',
      'reopened' => 'Reopened',
      _ => to == null ? e.kind : 'Status: $to',
    };
    return (e.note ?? '').isEmpty ? base : '$base ("${e.note}")';
  }

  Widget _composer(ComplaintDetail d) {
    return Material(
      color: Colors.white,
      elevation: 6,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (d.canInternal)
                Align(
                  alignment: Alignment.centerLeft,
                  child: SegmentedButton<bool>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: false, label: Text('Reply to customer')),
                      ButtonSegment(value: true, label: Text('Internal note')),
                    ],
                    selected: {_internal},
                    onSelectionChanged: (s) => setState(() => _internal = s.first),
                  ),
                ),
              if (_uploads.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: PendingUploadStrip(items: _uploads, onRemove: (p) => setState(() => _uploads.remove(p))),
                ),
              Row(
                children: [
                  IconButton(
                    tooltip: 'Attach a photo',
                    onPressed: _busy ? null : _addPhoto,
                    icon: const Icon(Icons.attach_file),
                  ),
                  Expanded(
                    child: TextField(
                      controller: _text,
                      minLines: 1,
                      maxLines: 4,
                      maxLength: 2000,
                      decoration: InputDecoration(
                        counterText: '',
                        hintText: _internal ? 'Internal note (hidden from the customer)' : 'Write a message',
                        fillColor: _internal ? const Color(0xFFFFF6DD) : Colors.white,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  IconButton.filled(
                    tooltip: 'Send',
                    onPressed: _busy ? null : _send,
                    icon: _busy
                        ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                        : const Icon(Icons.send),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CommentTile extends StatelessWidget {
  const _CommentTile({required this.comment});

  final ComplaintComment comment;

  @override
  Widget build(BuildContext context) {
    final m = comment;
    final muted = Theme.of(context).textTheme.bodySmall?.copyWith(color: AppColors.muted);
    if (m.isSystem) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Center(child: Text('${m.body}  -  ${formatDateTime(m.createdAt)}', style: muted, textAlign: TextAlign.center)),
      );
    }
    final fromCustomer = m.authorRole == 'customer';
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Align(
        alignment: fromCustomer ? Alignment.centerRight : Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.82),
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: m.internal
                  ? const Color(0xFFFFF6DD)
                  : fromCustomer
                      ? AppColors.burgundy.withValues(alpha: 0.12)
                      : Colors.white,
              border: Border.all(color: m.internal ? const Color(0xFFE8D28A) : AppColors.border),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(spacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  Text(m.authorName.isEmpty ? m.authorRole : m.authorName,
                      style: const TextStyle(fontWeight: FontWeight.w700)),
                  if (m.internal) const Pill(label: 'Internal', color: AppColors.warning),
                ]),
                const SizedBox(height: 4),
                Text(m.body),
                if (m.attachments.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  AttachmentGrid(attachments: m.attachments),
                ],
                const SizedBox(height: 4),
                Text(formatDateTime(m.createdAt), style: muted),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
