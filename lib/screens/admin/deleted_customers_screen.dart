import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/format.dart';
import '../../core/theme.dart';
import '../../models/deleted_customer.dart';
import '../../providers/auth_provider.dart';
import '../../providers/customers_provider.dart';
import '../../providers/load_state.dart';
import '../../widgets/common.dart';
import '../../widgets/measurement_form.dart';
import 'discounts_screen.dart';

/// Archive of customers who deleted their own account. Kept apart from the
/// live customer list. If the same email registers again, that is a new
/// customer record and appears in the normal list; the entry here is untouched.
class DeletedCustomersScreen extends StatefulWidget {
  const DeletedCustomersScreen({super.key});

  @override
  State<DeletedCustomersScreen> createState() => _DeletedCustomersScreenState();
}

class _DeletedCustomersScreenState extends State<DeletedCustomersScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    if (!mounted) return;
    final admin = context.read<AuthProvider>().user;
    if (admin == null) return;
    await context.read<CustomersProvider>().loadDeleted(admin);
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<CustomersProvider>();
    final list = provider.deletedCustomers;

    Widget body;
    if (provider.deletedState == LoadState.loading && list.isEmpty) {
      body = ListView.separated(
        padding: const EdgeInsets.all(16),
        itemCount: 3,
        separatorBuilder: (context, index) => const SizedBox(height: 12),
        itemBuilder: (context, index) => const SkeletonBox(height: 84, radius: 16),
      );
    } else if (provider.deletedState == LoadState.error && list.isEmpty) {
      body = ErrorState(
        message: provider.deletedError ?? 'We could not load deleted accounts.',
        onRetry: _load,
      );
    } else if (list.isEmpty) {
      body = const EmptyState(
        icon: Icons.person_off_outlined,
        title: 'No deleted accounts',
        message: 'Customers who delete their account will be listed here with their details.',
      );
    } else {
      body = RefreshIndicator(
        onRefresh: _load,
        child: ListView.separated(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          itemCount: list.length,
          separatorBuilder: (context, index) => const SizedBox(height: 12),
          itemBuilder: (context, index) => _DeletedCustomerCard(customer: list[index]),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Deleted accounts')),
      body: body,
    );
  }
}

class _DeletedCustomerCard extends StatelessWidget {
  const _DeletedCustomerCard({required this.customer});

  final DeletedCustomer customer;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final c = customer;
    final discount = c.discount;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        shape: const Border(),
        collapsedShape: const Border(),
        leading: const CircleAvatar(
          backgroundColor: AppColors.border,
          child: Icon(Icons.person_off_outlined, color: AppColors.muted),
        ),
        title: Text(c.name, style: const TextStyle(fontWeight: FontWeight.w800)),
        subtitle: Text(
          '${c.email}\nDeleted ${formatDateTime(c.deletedAt)}',
          style: textTheme.bodySmall?.copyWith(color: AppColors.muted),
        ),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InfoRow(icon: Icons.mail_outline, label: 'Email', value: c.email),
          InfoRow(
            icon: Icons.phone_outlined,
            label: 'Phone',
            value: c.phone.isEmpty ? 'Not set' : c.phone,
          ),
          InfoRow(
            icon: Icons.location_on_outlined,
            label: 'Address',
            value: c.address.isEmpty ? 'Not set' : c.address,
          ),
          InfoRow(
            icon: Icons.event_outlined,
            label: 'Account created',
            value: formatShortDate(c.accountCreatedAt),
          ),
          InfoRow(
            icon: Icons.delete_outline,
            label: 'Account deleted',
            value: formatDateTime(c.deletedAt),
          ),
          InfoRow(icon: Icons.badge_outlined, label: 'Customer ID', value: c.originalUserId),
          InfoRow(
            icon: Icons.receipt_long_outlined,
            label: 'Orders',
            value: '${c.orderCount}',
          ),
          InfoRow(
            icon: Icons.payments_outlined,
            label: 'Lifetime Spending',
            value: formatMoney(c.lifetimeSpendingMinor),
          ),
          if (discount != null)
            InfoRow(
              icon: Icons.local_offer_outlined,
              label: 'Customer discount',
              value:
                  '${describeDiscount(discount.kind, discount.value)}${discount.active ? '' : ' (inactive)'}',
            ),
          const SizedBox(height: 4),
          Text('Saved measurements',
              style: textTheme.bodySmall?.copyWith(color: AppColors.muted)),
          const SizedBox(height: 6),
          if (c.measurements.isEmpty)
            Text('None saved', style: textTheme.bodyMedium)
          else
            MeasurementSummary(measurements: c.measurements),
        ],
      ),
    );
  }
}
