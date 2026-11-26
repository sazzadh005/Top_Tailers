import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/format.dart';
import '../../core/theme.dart';
import '../../models/order.dart';
import '../../models/requests.dart';
import '../../providers/auth_provider.dart';
import '../../providers/catalog_provider.dart';
import '../../providers/customers_provider.dart';
import '../../providers/feedback_provider.dart';
import '../../providers/load_state.dart';
import '../../providers/orders_provider.dart';
import '../../providers/requests_provider.dart';
import '../../widgets/common.dart';
import '../../widgets/ui.dart';
import '../shared/order_detail_screen.dart';

/// Admin landing page: key figures, order trends and what needs attention.
/// Every number is computed from data the providers already loaded.
class AdminDashboardScreen extends StatelessWidget {
  const AdminDashboardScreen({super.key, required this.onNavigate});

  /// Switches the admin shell to another tab (2 = Orders, 4 = Inbox).
  final ValueChanged<int> onNavigate;

  static const List<String> _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  Future<void> _refresh(BuildContext context) async {
    final admin = context.read<AuthProvider>().user;
    if (admin == null) return;
    await Future.wait<void>([
      context.read<OrdersProvider>().load(admin),
      context.read<CustomersProvider>().load(admin),
      context.read<FeedbackProvider>().loadAll(),
      context.read<RequestsProvider>().loadAll(),
      context.read<CatalogProvider>().loadFirstPage(),
    ]);
  }

  String _greeting() {
    final hour = DateTime.now().hour;
    if (hour < 12) return 'Good morning';
    if (hour < 18) return 'Good afternoon';
    return 'Good evening';
  }

  bool _isOpen(RequestStatus s) =>
      s == RequestStatus.received || s == RequestStatus.underReview;

  @override
  Widget build(BuildContext context) {
    final ordersProvider = context.watch<OrdersProvider>();
    final customers = context.watch<CustomersProvider>().customers;
    final catalog = context.watch<CatalogProvider>();
    final feedback = context.watch<FeedbackProvider>().all;
    final requests = context.watch<RequestsProvider>();
    final user = context.watch<AuthProvider>().user;
    final wide = Breakpoints.isWide(context);

    final all = ordersProvider.knownOrders;
    final loading = ordersProvider.state == LoadState.loading && all.isEmpty;

    final revenue = all
        .where((o) => o.status == OrderStatus.completed)
        .fold<int>(0, (sum, o) => sum + o.totalMinor);
    final pending = all.where((o) => o.status == OrderStatus.pending).length;
    final inProgress = all
        .where((o) =>
            o.status == OrderStatus.confirmed || o.status == OrderStatus.processing)
        .length;
    final refundsDue = all.where((o) => o.refundDue).length;
    final openRequests = requests.suggestions.where((s) => _isOpen(s.status)).length +
        requests.restocks.where((r) => _isOpen(r.status)).length;
    double? averageRating;
    if (feedback.isNotEmpty) {
      averageRating =
          feedback.fold<int>(0, (sum, f) => sum + f.rating) / feedback.length;
    }

    // Orders placed per day for the last seven days.
    final today = DateTime.now();
    final days = [
      for (var i = 6; i >= 0; i--)
        DateTime(today.year, today.month, today.day).subtract(Duration(days: i)),
    ];
    final perDay = [
      for (final d in days)
        all
            .where((o) =>
                o.orderDate.year == d.year &&
                o.orderDate.month == d.month &&
                o.orderDate.day == d.day)
            .length
            .toDouble(),
    ];
    final dayLabels = [for (final d in days) _weekdays[d.weekday - 1]];

    final recent = [...all]..sort((a, b) => b.orderDate.compareTo(a.orderDate));

    final stats = <Widget>[
      StatCard(
        icon: Icons.payments_outlined,
        label: 'Revenue (completed orders)',
        value: formatMoney(revenue),
        color: AppColors.success,
        onTap: () => onNavigate(2),
      ),
      StatCard(
        icon: Icons.receipt_long_outlined,
        label: 'Total orders',
        value: '${all.length}',
        hint: inProgress == 0 ? null : '$inProgress in progress',
        color: AppColors.info,
        onTap: () => onNavigate(2),
      ),
      StatCard(
        icon: Icons.hourglass_top_outlined,
        label: 'Pending orders',
        value: '$pending',
        hint: pending == 0 ? 'All caught up' : 'Waiting for confirmation',
        color: AppColors.warning,
        onTap: () => onNavigate(2),
      ),
      StatCard(
        icon: Icons.people_outline,
        label: 'Customers',
        value: '${customers.length}',
        color: AppColors.burgundy,
        onTap: () => onNavigate(3),
      ),
      StatCard(
        icon: Icons.inventory_2_outlined,
        label: 'Products',
        value: '${catalog.total}',
        color: AppColors.burgundyDark,
        onTap: () => onNavigate(1),
      ),
      StatCard(
        icon: Icons.star_outline,
        label: 'Average rating',
        value: averageRating == null ? '-' : averageRating.toStringAsFixed(1),
        hint: feedback.isEmpty ? 'No feedback yet' : 'From ${feedback.length} reviews',
        color: AppColors.gold,
        onTap: () => onNavigate(4),
      ),
    ];

    final trend = Panel(
      title: 'Orders, last 7 days',
      child: MiniBarChart(values: perDay, labels: dayLabels),
    );

    final statusPanel = Panel(
      title: 'Orders by status',
      child: Column(
        children: [
          for (final s in OrderStatus.values)
            HBarRow(
              label: s.label,
              value: all.where((o) => o.status == s).length,
              total: all.length,
              color: statusColor(s),
            ),
        ],
      ),
    );

    final attention = Panel(
      title: 'Needs attention',
      child: Column(
        children: [
          _AttentionRow(
            icon: Icons.hourglass_top_outlined,
            label: 'Orders waiting for confirmation',
            count: pending,
            color: AppColors.warning,
            onTap: () => onNavigate(2),
          ),
          _AttentionRow(
            icon: Icons.currency_exchange,
            label: 'Refunds due on cancelled online orders',
            count: refundsDue,
            color: AppColors.danger,
            onTap: () => onNavigate(2),
          ),
          _AttentionRow(
            icon: Icons.inbox_outlined,
            label: 'Open suggestions and restock requests',
            count: openRequests,
            color: AppColors.info,
            onTap: () => onNavigate(4),
          ),
        ],
      ),
    );

    final recentPanel = Panel(
      title: 'Recent orders',
      trailing: TextButton(
        onPressed: () => onNavigate(2),
        child: const Text('View all'),
      ),
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
      child: recent.isEmpty
          ? const Padding(
              padding: EdgeInsets.symmetric(vertical: 24),
              child: Center(child: Text('Customer orders will appear here.')),
            )
          : Column(
              children: [
                for (final o in recent.take(6))
                  _RecentOrderRow(
                    order: o,
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => OrderDetailScreen(orderId: o.id, adminView: true),
                      ),
                    ),
                  ),
              ],
            ),
    );

    final firstName = (user?.name ?? '').split(' ').first;

    return RefreshIndicator(
      onRefresh: () => _refresh(context),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(wide ? 28 : 16, wide ? 4 : 12, wide ? 28 : 16, 24),
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      firstName.isEmpty ? _greeting() : '${_greeting()}, $firstName',
                      style: Theme.of(context)
                          .textTheme
                          .titleLarge
                          ?.copyWith(fontWeight: FontWeight.w800),
                    ),
                    Text(
                      '${formatShortDate(today)}  |  figures cover ${all.length} loaded ${all.length == 1 ? 'order' : 'orders'}',
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: AppColors.muted),
                    ),
                  ],
                ),
              ),
              IconButton.filledTonal(
                tooltip: 'Refresh dashboard',
                onPressed: () => _refresh(context),
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (loading)
            ResponsiveWrap(
              minTileWidth: 150,
              spacing: 12,
              minColumns: 2,
              children: [for (var i = 0; i < 6; i++) const SkeletonBox(height: 104, radius: 20)],
            )
          else
            ResponsiveWrap(minTileWidth: 150, spacing: 12, minColumns: 2, children: stats),
          const SizedBox(height: 16),
          if (wide) ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 3, child: trend),
                const SizedBox(width: 16),
                Expanded(flex: 2, child: statusPanel),
              ],
            ),
            const SizedBox(height: 16),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 3, child: recentPanel),
                const SizedBox(width: 16),
                Expanded(flex: 2, child: attention),
              ],
            ),
          ] else ...[
            attention,
            const SizedBox(height: 16),
            trend,
            const SizedBox(height: 16),
            statusPanel,
            const SizedBox(height: 16),
            recentPanel,
          ],
        ],
      ),
    );
  }
}

class _AttentionRow extends StatelessWidget {
  const _AttentionRow({
    required this.icon,
    required this.label,
    required this.count,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final int count;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final active = count > 0;
    final tone = active ? color : AppColors.muted;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            Container(
              height: 38,
              width: 38,
              decoration: BoxDecoration(
                color: tone.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, size: 20, color: tone),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
            const SizedBox(width: 8),
            Pill(label: '$count', color: tone),
          ],
        ),
      ),
    );
  }
}

class _RecentOrderRow extends StatelessWidget {
  const _RecentOrderRow({required this.order, required this.onTap});

  final AppOrder order;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            Container(
              height: 40,
              width: 40,
              decoration: BoxDecoration(
                color: statusColor(order.status).withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(Icons.receipt_long_outlined,
                  size: 20, color: statusColor(order.status)),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    order.reference,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                  Text(
                    '${order.customerName}  |  ${formatRelative(order.orderDate)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.bodySmall?.copyWith(color: AppColors.muted),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  formatMoney(order.totalMinor),
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 4),
                StatusChip(status: order.status),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
