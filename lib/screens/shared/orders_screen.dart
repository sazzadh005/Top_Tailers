import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/format.dart';
import '../../core/theme.dart';
import '../../models/order.dart';
import '../../models/payment.dart';
import '../../providers/auth_provider.dart';
import '../../providers/load_state.dart';
import '../../providers/orders_provider.dart';
import '../../widgets/common.dart';
import '../../widgets/ui.dart';
import 'order_detail_screen.dart';

/// Order list with search and filters, shared by customers ("Order history")
/// and the shop admin ("Manage orders"). Which orders are visible is decided
/// by the repository from the signed-in user, never by this widget.
class OrdersScreen extends StatefulWidget {
  const OrdersScreen({super.key, this.adminView = false, this.onBrowse});

  final bool adminView;
  final VoidCallback? onBrowse;

  @override
  State<OrdersScreen> createState() => _OrdersScreenState();
}

class _OrdersScreenState extends State<OrdersScreen> {
  final _search = TextEditingController();

  static final List<String> _labels = [
    'All',
    ...OrderStatus.values.map((s) => s.label),
  ];

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _refresh() => context.read<OrdersProvider>().refresh();

  Future<void> _openFilters() async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => const _OrderFilterSheet(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<OrdersProvider>();
    final user = context.watch<AuthProvider>().user;
    final q = provider.query;
    final orders = provider.orders;
    final statusIndex = q.status == null ? 0 : q.status!.index + 1;
    final wide = Breakpoints.isWide(context);
    final extraFilters = (q.paymentStatus != null ? 1 : 0) + (q.from != null || q.to != null ? 1 : 0);

    Widget body;
    if (provider.state == LoadState.loading && orders.isEmpty) {
      body = ListView.separated(
        padding: const EdgeInsets.all(16),
        itemCount: 4,
        separatorBuilder: (context, index) => const SizedBox(height: 8),
        itemBuilder: (context, index) => const SkeletonBox(height: 120, radius: 16),
      );
    } else if (provider.state == LoadState.error) {
      body = ErrorState(
        message: provider.error ?? 'We could not load orders.',
        onRetry: _refresh,
      );
    } else if (orders.isEmpty) {
      final filtering = !q.isEmpty;
      body = RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            const SizedBox(height: 48),
            EmptyState(
              icon: filtering ? Icons.search_off : Icons.receipt_long_outlined,
              title: filtering ? 'No matching orders' : 'No orders yet',
              message: filtering
                  ? 'Try different words or clear the filters.'
                  : (widget.adminView
                      ? 'Customer orders will appear here.'
                      : 'Your placed orders will show up here so you can track them.'),
              actionLabel: filtering
                  ? 'Clear search'
                  : ((!widget.adminView && widget.onBrowse != null) ? 'Start Shopping' : null),
              onAction: filtering
                  ? () {
                      _search.clear();
                      context.read<OrdersProvider>().clearSearch();
                    }
                  : widget.onBrowse,
            ),
          ],
        ),
      );
    } else {
      body = RefreshIndicator(
        onRefresh: _refresh,
        child: (widget.adminView && wide)
            ? _OrdersTable(orders: orders)
            : ListView.separated(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: EdgeInsets.fromLTRB(wide ? 28 : 16, 8, wide ? 28 : 16, 24),
                itemCount: orders.length,
                separatorBuilder: (context, index) => const SizedBox(height: 12),
                itemBuilder: (context, index) => _OrderCard(
                  order: orders[index],
                  adminView: widget.adminView,
                ),
              ),
      );
    }

    return Column(
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(wide ? 28 : 16, 8, wide ? 28 : 16, 4),
          child: Row(
            children: [
              Expanded(
                child: AppSearchField(
                  controller: _search,
                  hint: widget.adminView
                      ? 'Order, customer, phone or product code'
                      : 'Order reference, product or phone',
                  onChanged: (v) => context.read<OrdersProvider>().setText(v),
                ),
              ),
              const SizedBox(width: 12),
              Badge(
                isLabelVisible: extraFilters > 0,
                label: Text('$extraFilters'),
                child: IconButton(
                  tooltip: 'Filters',
                  onPressed: _openFilters,
                  icon: const Icon(Icons.tune),
                  style: IconButton.styleFrom(
                    backgroundColor: AppColors.burgundy,
                    foregroundColor: Colors.white,
                    minimumSize: const Size(56, 56),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        FilterChips(
          labels: _labels,
          selectedIndex: statusIndex,
          onSelected: (i) => context
              .read<OrdersProvider>()
              .setStatus(i == 0 ? null : OrderStatus.values[i - 1]),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(wide ? 28 : 16, 0, wide ? 20 : 8, 0),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  provider.state == LoadState.ready
                      ? '${orders.length} ${orders.length == 1 ? 'order' : 'orders'}'
                      : ' ',
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(color: AppColors.muted),
                ),
              ),
              if (!q.isEmpty)
                TextButton(
                  onPressed: () {
                    _search.clear();
                    context.read<OrdersProvider>().clearSearch();
                  },
                  child: const Text('Clear all'),
                ),
            ],
          ),
        ),
        if (provider.state == LoadState.loading && orders.isNotEmpty)
          const LinearProgressIndicator(minHeight: 2),
        Expanded(child: user == null ? const SizedBox.shrink() : body),
      ],
    );
  }
}

class _OrderFilterSheet extends StatelessWidget {
  const _OrderFilterSheet();

  Future<void> _pickRange(BuildContext context) async {
    final provider = context.read<OrdersProvider>();
    final q = provider.query;
    final now = DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(now.year - 3),
      lastDate: DateTime(now.year + 1),
      initialDateRange: (q.from != null && q.to != null)
          ? DateTimeRange(start: q.from!, end: q.to!)
          : null,
    );
    if (picked != null) provider.setDateRange(picked.start, picked.end);
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<OrdersProvider>();
    final q = provider.query;
    final hasRange = q.from != null && q.to != null;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Payment status',
                style: Theme.of(context)
                    .textTheme
                    .titleMedium
                    ?.copyWith(fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _FilterOption(
                  label: 'Any',
                  selected: q.paymentStatus == null,
                  onTap: () => provider.setPaymentStatus(null),
                ),
                for (final s in PaymentStatus.values)
                  _FilterOption(
                    label: s.label,
                    selected: q.paymentStatus == s,
                    onTap: () => provider.setPaymentStatus(s),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            Text('Order date',
                style: Theme.of(context)
                    .textTheme
                    .titleMedium
                    ?.copyWith(fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () => _pickRange(context),
              icon: const Icon(Icons.date_range),
              label: Text(hasRange
                  ? '${formatShortDate(q.from!)} - ${formatShortDate(q.to!)}'
                  : 'Choose date range'),
            ),
            if (hasRange)
              TextButton(
                onPressed: () => provider.setDateRange(null, null),
                child: const Text('Clear dates'),
              ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Done'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A choice chip with explicit colours, so it is readable before and after it is
/// selected regardless of the surrounding sheet or theme.
class _FilterOption extends StatelessWidget {
  const _FilterOption({required this.label, required this.selected, required this.onTap});

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      showCheckmark: false,
      selectedColor: AppColors.burgundy,
      backgroundColor: Colors.white,
      side: BorderSide(color: selected ? AppColors.burgundy : AppColors.fieldBorder),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      labelStyle: TextStyle(
        color: selected ? Colors.white : AppColors.ink,
        fontWeight: FontWeight.w600,
      ),
      onSelected: (_) => onTap(),
    );
  }
}

void _openOrder(BuildContext context, AppOrder order, bool adminView) {
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => OrderDetailScreen(orderId: order.id, adminView: adminView),
    ),
  );
}

/// Desktop table used by the admin view.
class _OrdersTable extends StatelessWidget {
  const _OrdersTable({required this.orders});

  final List<AppOrder> orders;

  static const List<TableCol> _columns = [
    TableCol('Order', 3),
    TableCol('Customer', 3),
    TableCol('Items', 2),
    TableCol('Payment', 3),
    TableCol('Status', 2),
    TableCol('Total', 2, end: true),
  ];

  @override
  Widget build(BuildContext context) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(28, 8, 28, 24),
      children: [
        Container(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: const Color(0xFFF1F1F1)),
          ),
          child: Column(
            children: [
              const TableHeader(columns: _columns, trailingWidth: 28),
              for (var i = 0; i < orders.length; i++) ...[
                if (i > 0) const Divider(height: 1),
                _OrderTableRow(order: orders[i]),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _OrderTableRow extends StatelessWidget {
  const _OrderTableRow({required this.order});

  final AppOrder order;

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall?.copyWith(color: AppColors.muted);
    return InkWell(
      onTap: () => _openOrder(context, order, true),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            Expanded(
              flex: 3,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(order.reference,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w800)),
                  Text(formatDateTime(order.orderDate), style: small),
                ],
              ),
            ),
            Expanded(
              flex: 3,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(order.customerName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  Text(order.contactPhone, style: small),
                ],
              ),
            ),
            Expanded(
              flex: 2,
              child: Text('${order.itemCount} ${order.itemCount == 1 ? 'item' : 'items'}'),
            ),
            Expanded(
              flex: 3,
              child: Align(
                alignment: Alignment.centerLeft,
                child: PaymentChip(payment: order.payment),
              ),
            ),
            Expanded(
              flex: 2,
              child: Align(
                alignment: Alignment.centerLeft,
                child: StatusChip(status: order.status),
              ),
            ),
            Expanded(
              flex: 2,
              child: Text(
                formatMoney(order.totalMinor),
                textAlign: TextAlign.end,
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
            ),
            const SizedBox(width: 28, child: Icon(Icons.chevron_right, color: AppColors.muted)),
          ],
        ),
      ),
    );
  }
}

class _OrderCard extends StatelessWidget {
  const _OrderCard({required this.order, required this.adminView});

  final AppOrder order;
  final bool adminView;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final muted = textTheme.bodySmall?.copyWith(color: AppColors.muted);
    // The status colour is a left border, not an IntrinsicHeight row: intrinsic-height
    // measurement of Wrap/Text is what produced the "bottom overflowed by 1.00 pixels" stripe.
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openOrder(context, order, adminView),
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(left: BorderSide(color: statusColor(order.status), width: 5)),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        order.reference,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.titleSmall
                            ?.copyWith(fontWeight: FontWeight.w800, letterSpacing: 0.3),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      formatMoney(order.totalMinor),
                      style: textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: AppColors.ink,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  adminView
                      ? '${formatDateTime(order.orderDate)}  |  ${order.customerName}  |  ${order.contactPhone}'
                      : formatDateTime(order.orderDate),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: muted,
                ),
                const SizedBox(height: 6),
                Text(
                  order.items.map((i) => '${i.productName} x${i.quantity}').join(', '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.bodySmall,
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    StatusChip(status: order.status),
                    PaymentChip(payment: order.payment),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
