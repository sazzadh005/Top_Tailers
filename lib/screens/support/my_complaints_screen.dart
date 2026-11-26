import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/format.dart';
import '../../core/theme.dart';
import '../../providers/complaints_provider.dart';
import '../../providers/load_state.dart';
import '../../widgets/common.dart';
import 'complaint_detail_screen.dart';
import 'complaint_form_screen.dart';
import 'support_widgets.dart';

/// The customer's complaints with ticket status.
class MyComplaintsScreen extends StatefulWidget {
  const MyComplaintsScreen({super.key});

  @override
  State<MyComplaintsScreen> createState() => _MyComplaintsScreenState();
}

class _MyComplaintsScreenState extends State<MyComplaintsScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) context.read<ComplaintsProvider>().loadMine();
    });
  }

  Future<void> _raise() async {
    await Navigator.of(context).push(MaterialPageRoute<bool>(builder: (_) => const ComplaintFormScreen()));
    if (mounted) context.read<ComplaintsProvider>().loadMine();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.watch<ComplaintsProvider>();
    Widget body;
    if (p.mineState == LoadState.loading && p.mine.isEmpty) {
      body = const Center(child: CircularProgressIndicator());
    } else if (p.mineState == LoadState.error && p.mine.isEmpty) {
      body = ErrorState(message: p.mineError ?? 'We could not load your complaints.', onRetry: p.loadMine);
    } else if (p.mine.isEmpty) {
      body = const EmptyState(
        icon: Icons.support_agent_outlined,
        title: 'No complaints',
        message: 'If something went wrong, raise a complaint and we will look into it.',
      );
    } else {
      body = RefreshIndicator(
        onRefresh: p.loadMine,
        child: ListView.separated(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
          itemCount: p.mine.length,
          separatorBuilder: (context, i) => const SizedBox(height: 12),
          itemBuilder: (context, i) {
            final c = p.mine[i];
            return Card(
              child: InkWell(
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => ComplaintDetailScreen(complaintId: c.id)),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        Expanded(child: Text(c.ticketNo, style: const TextStyle(fontWeight: FontWeight.w800))),
                        ComplaintStatusPill(status: c.status),
                      ]),
                      const SizedBox(height: 6),
                      Text(c.subject),
                      const SizedBox(height: 4),
                      Text('${c.category} - ${c.subcategory}',
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(color: AppColors.muted)),
                      Text('Raised ${formatDateTime(c.createdAt)}',
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(color: AppColors.muted)),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(title: const Text('My complaints')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _raise,
        icon: const Icon(Icons.add),
        label: const Text('Raise complaint'),
      ),
      body: body,
    );
  }
}
