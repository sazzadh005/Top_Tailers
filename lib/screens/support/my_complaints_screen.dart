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
      // Compact history: one row per complaint with its status, assigned officer and a View button.
      body = RefreshIndicator(
        onRefresh: p.loadMine,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(8, 8, 8, 96),
          children: [
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: DataTable(
                columnSpacing: 16,
                headingRowHeight: 40,
                dataRowMinHeight: 48,
                dataRowMaxHeight: 56,
                columns: const [
                  DataColumn(label: Text('Ticket')),
                  DataColumn(label: Text('Subject')),
                  DataColumn(label: Text('Status')),
                  DataColumn(label: Text('Officer')),
                  DataColumn(label: Text('Raised')),
                  DataColumn(label: Text('')),
                ],
                rows: [
                  for (final c in p.mine)
                    DataRow(cells: [
                      DataCell(Text(c.ticketNo, style: const TextStyle(fontWeight: FontWeight.w700))),
                      DataCell(ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 180), child: Text(c.subject, overflow: TextOverflow.ellipsis))),
                      DataCell(ComplaintStatusPill(status: c.status)),
                      DataCell(Text(c.assignedOfficerName ?? 'Not assigned yet')),
                      DataCell(Text(formatShortDate(c.createdAt))),
                      DataCell(TextButton(
                        onPressed: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(builder: (_) => ComplaintDetailScreen(complaintId: c.id)),
                        ),
                        child: const Text('View'),
                      )),
                    ]),
                ],
              ),
            ),
            const Padding(
              padding: EdgeInsets.all(12),
              child: Text('Closed complaints stay here for 15 days after they are closed.',
                  style: TextStyle(color: AppColors.muted)),
            ),
          ],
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
