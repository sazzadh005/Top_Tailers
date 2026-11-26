import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/auth_provider.dart';
import '../../providers/notifications_provider.dart';
import '../../widgets/ui.dart';
import '../shared/notifications_screen.dart';
import '../shared/profile_screen.dart';
import '../support/service_hub_screen.dart';

/// Home for Shop Managers: customer service (complaints / live chat, by
/// permission) and their profile. Managers never see orders, products,
/// customers or other managers: those screens are not reachable from here,
/// and the backend refuses those calls for the manager role anyway.
class ManagerShell extends StatefulWidget {
  const ManagerShell({super.key});

  @override
  State<ManagerShell> createState() => _ManagerShellState();
}

class _ManagerShellState extends State<ManagerShell> {
  int _index = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final user = context.read<AuthProvider>().user;
      if (user != null) context.read<NotificationsProvider>().load(user.id);
    });
  }

  @override
  Widget build(BuildContext context) {
    final unread = context.select<NotificationsProvider, int>((n) => n.unreadCount);
    return PopScope(
      canPop: _index == 0,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) setState(() => _index = 0);
      },
      child: AdaptiveShell(
        darkSidebar: true,
        sidebarLabel: 'Manager console',
        title: _index == 0 ? 'Customer service' : 'My Profile',
        subtitle: _index == 0 ? 'Complaints and live chat' : 'Your account',
        index: _index,
        onSelect: (i) => setState(() => _index = i),
        items: const [
          NavItem(icon: Icons.support_agent_outlined, selectedIcon: Icons.support_agent, label: 'Service'),
          NavItem(icon: Icons.person_outline, selectedIcon: Icons.person, label: 'Profile'),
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
        ],
        body: IndexedStack(
          index: _index,
          children: const [ServiceHubScreen(), ProfileScreen()],
        ),
      ),
    );
  }
}
