import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/format.dart';
import '../../core/theme.dart';
import '../../providers/auth_provider.dart';
import '../../providers/customers_provider.dart';
import '../../providers/load_state.dart';
import '../../providers/orders_provider.dart';
import '../../widgets/common.dart';
import '../../widgets/ui.dart';
import '../shared/user_avatar.dart';
import 'admin_customer_detail_screen.dart';
import 'deleted_customers_screen.dart';
import 'discounts_screen.dart';

/// Admin customer list with order count, Lifetime Spending and discount status.
class AdminCustomersScreen extends StatefulWidget {
  const AdminCustomersScreen({super.key});

  @override
  State<AdminCustomersScreen> createState() => _AdminCustomersScreenState();
}

class _AdminCustomersScreenState extends State<AdminCustomersScreen> {
  String _query = '';
  final TextEditingController _search = TextEditingController();

  static const List<TableCol> _columns = [
    TableCol('Customer', 4),
    TableCol('Phone', 2),
    TableCol('Orders', 1),
    TableCol('Lifetime spending', 2),
    TableCol('Discount', 2),
  ];

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    final admin = context.read<AuthProvider>().user;
    if (admin == null) return;
    await Future.wait([
      context.read<CustomersProvider>().load(admin),
      context.read<OrdersProvider>().load(admin),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<CustomersProvider>();
    final wide = Breakpoints.isWide(context);
    final q = _query.trim().toLowerCase();
    final customers = provider.customers.where((c) {
      if (q.isEmpty) return true;
      return c.name.toLowerCase().contains(q) ||
          c.email.toLowerCase().contains(q) ||
          c.phone.contains(q) ||
          c.id.toLowerCase().contains(q);
    }).toList();

    Widget body;
    if (provider.state == LoadState.loading && provider.customers.isEmpty) {
      body = ListView.separated(
        padding: const EdgeInsets.all(16),
        itemCount: 4,
        separatorBuilder: (context, index) => const SizedBox(height: 12),
        itemBuilder: (context, index) => const SkeletonBox(height: 84, radius: 16),
      );
    } else if (provider.state == LoadState.error && provider.customers.isEmpty) {
      body = ErrorState(
        message: provider.error ?? 'We could not load customers.',
        onRetry: _refresh,
      );
    } else if (customers.isEmpty) {
      body = EmptyState(
        icon: Icons.people_outline,
        title: provider.customers.isEmpty ? 'No customers yet' : 'No matching customers',
        message: provider.customers.isEmpty
            ? 'Registered customers will appear here.'
            : 'Try a different name, phone, email or ID.',
      );
    } else {
      void open(String id) => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => AdminCustomerDetailScreen(customerId: id),
            ),
          );

      if (wide) {
        body = RefreshIndicator(
          onRefresh: _refresh,
          child: ListView.builder(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(28, 8, 28, 24),
            itemCount: customers.length + 1,
            itemBuilder: (context, index) {
              if (index == 0) return const TableHeader(columns: _columns, trailingWidth: 28);
              final c = customers[index - 1];
              final summary = provider.summaryFor(c.id);
              final discount = provider.discountFor(c.id);
              final orderCount = summary?.orderCount ?? 0;
              return Container(
                decoration: BoxDecoration(
                  color: Colors.white,
                  border: const Border(
                    left: BorderSide(color: Color(0xFFF1F1F1)),
                    right: BorderSide(color: Color(0xFFF1F1F1)),
                    bottom: BorderSide(color: Color(0xFFF1F1F1)),
                  ),
                  borderRadius: index == customers.length
                      ? const BorderRadius.vertical(bottom: Radius.circular(16))
                      : null,
                ),
                child: InkWell(
                  onTap: () => open(c.id),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                    child: Row(
                      children: [
                        Expanded(
                          flex: 4,
                          child: Row(
                            children: [
                              UserAvatar(user: c, radius: 20),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(c.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontWeight: FontWeight.w700)),
                                    Text(c.email,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: Theme.of(context)
                                            .textTheme
                                            .bodySmall
                                            ?.copyWith(color: AppColors.muted)),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        Expanded(flex: 2, child: Text(c.phone)),
                        Expanded(flex: 1, child: Text('$orderCount')),
                        Expanded(
                          flex: 2,
                          child: Text(
                            formatMoney(summary?.lifetimeSpendingMinor ?? 0),
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                        Expanded(
                          flex: 2,
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: discount == null
                                ? const Text('-')
                                : Pill(
                                    label: discount.active
                                        ? describeDiscount(discount.kind, discount.value)
                                        : 'Inactive',
                                    color: discount.active
                                        ? AppColors.burgundy
                                        : AppColors.muted,
                                  ),
                          ),
                        ),
                        const SizedBox(
                          width: 28,
                          child: Icon(Icons.chevron_right, color: AppColors.muted),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        );
      } else {
        body = RefreshIndicator(
          onRefresh: _refresh,
          child: ListView.separated(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            itemCount: customers.length,
            separatorBuilder: (context, index) => const SizedBox(height: 12),
            itemBuilder: (context, index) {
              final c = customers[index];
              final summary = provider.summaryFor(c.id);
              final orderCount = summary?.orderCount ?? 0;
              final spending = summary?.lifetimeSpendingMinor ?? 0;
              final discount = provider.discountFor(c.id);
              return Card(
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => open(c.id),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      children: [
                        UserAvatar(user: c, radius: 24),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(c.name,
                                  style: const TextStyle(fontWeight: FontWeight.w800)),
                              Text('${c.phone}  |  ${c.id}',
                                  style: Theme.of(context)
                                      .textTheme
                                      .bodySmall
                                      ?.copyWith(color: AppColors.muted)),
                              const SizedBox(height: 6),
                              Wrap(
                                spacing: 6,
                                runSpacing: 4,
                                children: [
                                  Pill(
                                    label:
                                        '$orderCount ${orderCount == 1 ? 'order' : 'orders'}',
                                    color: AppColors.info,
                                  ),
                                  Pill(
                                    label: 'Spent ${formatMoney(spending)}',
                                    color: AppColors.success,
                                  ),
                                  if (discount != null)
                                    Pill(
                                      label: discount.active
                                          ? describeDiscount(discount.kind, discount.value)
                                          : 'Discount inactive',
                                      color: discount.active
                                          ? AppColors.burgundy
                                          : AppColors.muted,
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        const Icon(Icons.chevron_right),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        );
      }
    }

    return Column(
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(wide ? 28 : 16, 8, wide ? 28 : 16, 4),
          child: AppSearchField(
            controller: _search,
            hint: 'Search customers by name, phone, email or ID',
            onChanged: (v) => setState(() => _query = v),
          ),
        ),
        Align(
          alignment: Alignment.centerRight,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: wide ? 20 : 8),
            child: TextButton.icon(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const DeletedCustomersScreen()),
              ),
              icon: const Icon(Icons.person_off_outlined, size: 18),
              label: const Text('Deleted accounts'),
            ),
          ),
        ),
        Expanded(child: body),
      ],
    );
  }
}
