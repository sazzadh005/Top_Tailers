import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/app_user.dart';
import '../../models/order.dart';
import '../../models/requests.dart';
import '../../providers/auth_provider.dart';
import '../../providers/catalog_provider.dart';
import '../../providers/customers_provider.dart';
import '../../providers/feedback_provider.dart';
import '../../providers/notifications_provider.dart';
import '../../providers/orders_provider.dart';
import '../../providers/requests_provider.dart';
import '../../widgets/ui.dart';
import '../shared/notifications_screen.dart';
import '../shared/orders_screen.dart';
import '../shared/profile_screen.dart';
import '../shared/user_avatar.dart';
import '../support/service_hub_screen.dart';
import 'users_screen.dart';
import 'admin_dashboard_screen.dart';
import 'admin_inbox_screen.dart';
import 'admin_products_screen.dart';

/// Shop Admin home: Dashboard, Products, Orders, Users, Inbox, Service, and the
/// Profile page (opened from the sidebar footer or the avatar).
///
/// The role split is a demonstration convenience. A real backend must
/// authenticate the admin and authorize every admin action.
class AdminShell extends StatefulWidget {
  const AdminShell({super.key});

  @override
  State<AdminShell> createState() => _AdminShellState();
}

class _AdminShellState extends State<AdminShell> {
  int _index = 0;

  static const int _profileTab = 6;

  static const List<String> _titles = [
    'Dashboard',
    'Products',
    'Orders',
    'Users',
    'Feedback & Requests',
    'Customer service',
    'My Profile',
  ];

  static const List<String> _subtitles = [
    'Shop performance at a glance',
    'Catalogue, pricing and discounts',
    'Track and fulfil customer orders',
    'Customers and shop managers',
    'Customer feedback, suggestions and restock requests',
    'Complaints and live chat',
    'Your account',
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final admin = context.read<AuthProvider>().user;
      if (admin == null) return;
      context.read<CatalogProvider>().loadFirstPage();
      context.read<OrdersProvider>().load(admin);
      context.read<CustomersProvider>().load(admin);
      context.read<FeedbackProvider>().loadAll();
      context.read<RequestsProvider>().loadAll();
      context.read<NotificationsProvider>().load(admin.id);
    });
  }

  void _go(int i) => setState(() => _index = i);

  @override
  Widget build(BuildContext context) {
    final pending = context.select<OrdersProvider, int>(
      (o) => o.knownOrders.where((x) => x.status == OrderStatus.pending).length,
    );
    final openRequests = context.select<RequestsProvider, int>(
      (r) =>
          r.suggestions.where(_isOpen).length +
          r.restocks.where((x) => _isOpenStatus(x.status)).length,
    );
    final unread = context.select<NotificationsProvider, int>((n) => n.unreadCount);
    final user = context.select<AuthProvider, AppUser?>((a) => a.user);

    return PopScope(
      canPop: _index == 0,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _go(0);
      },
      child: AdaptiveShell(
        darkSidebar: true,
        sidebarLabel: 'Admin console',
        title: _titles[_index],
        subtitle: _subtitles[_index],
        index: _index,
        onSelect: _go,
        items: [
          const NavItem(
            icon: Icons.space_dashboard_outlined,
            selectedIcon: Icons.space_dashboard,
            label: 'Dashboard',
          ),
          const NavItem(
            icon: Icons.inventory_2_outlined,
            selectedIcon: Icons.inventory_2,
            label: 'Products',
          ),
          NavItem(
            icon: Icons.receipt_long_outlined,
            selectedIcon: Icons.receipt_long,
            label: 'Orders',
            badge: pending,
          ),
          const NavItem(
            icon: Icons.people_outline,
            selectedIcon: Icons.people,
            label: 'Users',
          ),
          NavItem(
            icon: Icons.inbox_outlined,
            selectedIcon: Icons.inbox,
            label: 'Inbox',
            badge: openRequests,
          ),
          const NavItem(
            icon: Icons.support_agent_outlined,
            selectedIcon: Icons.support_agent,
            label: 'Service',
          ),
        ],
        actions: [
          IconButton(
            tooltip: 'Notifications',
            icon: Badge(
              label: Text('$unread'),
              isLabelVisible: unread > 0,
              child: const Icon(Icons.notifications_outlined),
            ),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const NotificationsScreen()),
            ),
          ),
          if (user != null && !Breakpoints.isWide(context))
            IconButton(
              tooltip: 'My profile',
              onPressed: () => _go(_profileTab),
              icon: UserAvatar(user: user, radius: 16),
            ),
        ],
        sidebarFooter: user == null
            ? null
            : _SidebarUserCard(user: user, onTap: () => _go(_profileTab)),
        body: IndexedStack(
          index: _index,
          children: [
            AdminDashboardScreen(onNavigate: _go),
            const AdminProductsScreen(),
            const OrdersScreen(adminView: true),
            const UsersScreen(),
            const AdminInboxScreen(),
            const ServiceHubScreen(),
            const ProfileScreen(),
          ],
        ),
      ),
    );
  }

  static bool _isOpen(ProductSuggestion s) => _isOpenStatus(s.status);

  static bool _isOpenStatus(RequestStatus s) =>
      s == RequestStatus.received || s == RequestStatus.underReview;
}

class _SidebarUserCard extends StatelessWidget {
  const _SidebarUserCard({required this.user, required this.onTap});

  final AppUser user;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white.withValues(alpha: 0.07),
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              UserAvatar(user: user, radius: 18),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      user.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const Text(
                      'Profile & sign out',
                      style: TextStyle(color: Color(0xFFB7B7B7), fontSize: 12),
                    ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right, color: Color(0xFFB7B7B7)),
            ],
          ),
        ),
      ),
    );
  }
}
