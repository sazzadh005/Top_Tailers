import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_exception.dart';
import '../../core/format.dart';
import '../../core/theme.dart';
import '../../app/app_services.dart';
import '../../providers/auth_provider.dart';
import '../../providers/chat_provider.dart';
import '../../providers/complaints_provider.dart';
import '../../providers/managers_provider.dart';
import '../../providers/cart_provider.dart';
import '../../providers/catalog_provider.dart';
import '../../providers/customers_provider.dart';
import '../../providers/feedback_provider.dart';
import '../../providers/notifications_provider.dart';
import '../../providers/orders_provider.dart';
import '../../providers/requests_provider.dart';
import '../../providers/vouchers_provider.dart';
import '../../providers/wishlist_provider.dart';
import '../../widgets/common.dart';
import '../../widgets/ui.dart';
import '../customer/wishlist_screen.dart';
import 'edit_profile_screen.dart';
import 'measurements_screen.dart';
import 'my_feedback_screen.dart';
import 'requests_screen.dart';
import '../support/complaint_form_screen.dart';
import '../support/my_complaints_screen.dart';
import '../support/support_chat_screen.dart';
import 'user_avatar.dart';

/// Profile tab used by both customers and administrators.
class ProfileScreen extends StatelessWidget {
  const ProfileScreen({super.key});

  Future<void> _logout(BuildContext context) async {
    final ok = await confirmDialog(
      context,
      title: 'Log out?',
      message: 'You will need to sign in again to continue.',
      confirmLabel: 'Log out',
      destructive: true,
    );
    if (!ok || !context.mounted) return;
    final auth = context.read<AuthProvider>();
    final cart = context.read<CartProvider>();
    final orders = context.read<OrdersProvider>();
    final notifications = context.read<NotificationsProvider>();
    final wishlist = context.read<WishlistProvider>();
    final feedback = context.read<FeedbackProvider>();
    final requests = context.read<RequestsProvider>();
    final customers = context.read<CustomersProvider>();
    final managers = context.read<ManagersProvider>();
    final complaints = context.read<ComplaintsProvider>();
    final chats = context.read<ChatProvider>();
    final catalog = context.read<CatalogProvider>();
    final vouchers = context.read<VouchersProvider>();
    Navigator.of(context).popUntil((route) => route.isFirst);
    cart.clear();
    orders.reset();
    notifications.reset();
    wishlist.reset();
    feedback.reset();
    requests.reset();
    customers.reset();
    managers.reset();
    complaints.reset();
    chats.reset();
    catalog.reset();
    vouchers.reset();
    auth.logout();
  }

  /// Customers can delete their own account. The shop keeps the order history
  /// and an archive entry; the same email can register again as a new customer.
  Future<void> _deleteAccount(BuildContext context) async {
    final ok = await confirmDialog(
      context,
      title: 'Delete your account?',
      message:
          'Your profile, saved measurements, saved items and notifications will be removed and you will be signed out. '
          'The shop keeps a record of your past orders. You can register again with the same email at any time; it will be a new account.\n\n'
          'Orders that are still in progress must be cancelled or completed first.',
      confirmLabel: 'Delete account',
      destructive: true,
    );
    if (!ok || !context.mounted) return;
    final auth = context.read<AuthProvider>();
    final cart = context.read<CartProvider>();
    final orders = context.read<OrdersProvider>();
    final notifications = context.read<NotificationsProvider>();
    final wishlist = context.read<WishlistProvider>();
    final feedback = context.read<FeedbackProvider>();
    final requests = context.read<RequestsProvider>();
    final customers = context.read<CustomersProvider>();
    final catalog = context.read<CatalogProvider>();
    final complaints = context.read<ComplaintsProvider>();
    final chats = context.read<ChatProvider>();
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await auth.deleteAccount();
    } catch (e) {
      if (context.mounted) showAppSnack(context, errorText(e), error: true);
      return;
    }
    navigator.popUntil((route) => route.isFirst);
    cart.clear();
    orders.reset();
    notifications.reset();
    wishlist.reset();
    feedback.reset();
    requests.reset();
    customers.reset();
    complaints.reset();
    chats.reset();
    catalog.reset();
    messenger.showSnackBar(const SnackBar(content: Text('Your account has been deleted.')));
  }

  Widget _menuTile(
    BuildContext context, {
    required IconData icon,
    required String title,
    String? subtitle,
    required Widget Function() page,
  }) {
    return ListTile(
      leading: Container(
        height: 40,
        width: 40,
        decoration: BoxDecoration(
          color: AppColors.burgundy.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Icon(icon, size: 20, color: AppColors.burgundy),
      ),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: subtitle == null ? null : Text(subtitle),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page())),
    );
  }

  @override
  Widget build(BuildContext context) {
    final user = context.watch<AuthProvider>().user;
    if (user == null) return const SizedBox.shrink();
    final wishCount = context.watch<WishlistProvider>().count;
    final supportAvailable = context.read<AppServices>().support != null;

    final wide = Breakpoints.isWide(context);

    final hero = Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: AppColors.dark,
        borderRadius: BorderRadius.circular(28),
      ),
      child: Row(
        children: [
          UserAvatar(user: user, radius: 40),
          const SizedBox(width: 18),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  user.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                      ),
                ),
                const SizedBox(height: 2),
                Text(
                  user.email,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Color(0xFFB7B7B7)),
                ),
                const SizedBox(height: 10),
                Pill(
                  label: user.isAdmin ? 'Shop Admin' : (user.isManager ? 'Shop Manager' : 'Customer'),
                  color: AppColors.burgundy,
                  icon: user.isStaff
                      ? Icons.admin_panel_settings_outlined
                      : Icons.person_outline,
                ),
              ],
            ),
          ),
        ],
      ),
    );

    final details = Panel(
      title: 'Account details',
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
      child: Column(
        children: [
          InfoRow(icon: Icons.mail_outline, label: 'Email', value: user.email),
          const Divider(),
          InfoRow(icon: Icons.phone_outlined, label: 'Profile phone', value: user.phone),
          const Divider(),
          InfoRow(
            icon: Icons.location_on_outlined,
            label: 'Saved address',
            value: user.address.isEmpty ? 'Not set' : user.address,
          ),
          const Divider(),
          InfoRow(
            icon: Icons.event_outlined,
            label: 'Member since',
            value: formatShortDate(user.createdAt),
          ),
        ],
      ),
    );

    final menu = Panel(
      title: 'Manage',
      padding: const EdgeInsets.fromLTRB(8, 20, 8, 8),
      child: Column(
        children: [
          _menuTile(
            context,
            icon: Icons.edit_outlined,
            title: 'Edit profile',
            page: () => const EditProfileScreen(),
          ),
          if (user.isCustomer) ...[
            _menuTile(
              context,
              icon: Icons.straighten,
              title: 'My measurements',
              subtitle: user.measurements.isEmpty
                  ? 'Not saved yet'
                  : '${user.measurements.values.length} saved',
              page: () => const MeasurementsScreen(),
            ),
            _menuTile(
              context,
              icon: Icons.favorite_border,
              title: 'Saved items',
              subtitle: wishCount == 0 ? null : '$wishCount saved',
              page: () => const WishlistScreen(),
            ),
            _menuTile(
              context,
              icon: Icons.rate_review_outlined,
              title: 'My feedback',
              page: () => const MyFeedbackScreen(),
            ),
            _menuTile(
              context,
              icon: Icons.lightbulb_outline,
              title: 'Suggestions & restock requests',
              page: () => const RequestsScreen(),
            ),
            if (supportAvailable) ...[
              _menuTile(
                context,
                icon: Icons.report_problem_outlined,
                title: 'Raise a complaint',
                page: () => const ComplaintFormScreen(),
              ),
              _menuTile(
                context,
                icon: Icons.support_agent_outlined,
                title: 'My complaints',
                page: () => const MyComplaintsScreen(),
              ),
              _menuTile(
                context,
                icon: Icons.chat_bubble_outline,
                title: 'Live support chat',
                page: () => const SupportChatScreen(),
              ),
            ],
          ],
        ],
      ),
    );

    final actions = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            foregroundColor: AppColors.danger,
            side: const BorderSide(color: AppColors.danger),
          ),
          onPressed: () => _logout(context),
          icon: const Icon(Icons.logout),
          label: const Text('Log Out'),
        ),
        if (user.isCustomer) ...[
          const SizedBox(height: 8),
          TextButton.icon(
            style: TextButton.styleFrom(foregroundColor: AppColors.danger),
            onPressed: () => _deleteAccount(context),
            icon: const Icon(Icons.delete_outline),
            label: const Text('Delete my account'),
          ),
        ],
      ],
    );

    return ListView(
      padding: EdgeInsets.all(wide ? 28 : 16),
      children: [
        Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 980),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                hero,
                const SizedBox(height: 16),
                if (wide)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: details),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [menu, const SizedBox(height: 16), actions],
                        ),
                      ),
                    ],
                  )
                else ...[
                  details,
                  const SizedBox(height: 16),
                  menu,
                  const SizedBox(height: 20),
                  actions,
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}
