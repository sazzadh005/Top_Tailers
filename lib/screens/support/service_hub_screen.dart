import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/app_user.dart';
import '../../models/support.dart';
import '../../providers/auth_provider.dart';
import '../../widgets/common.dart';
import 'chat_report_screen.dart';
import 'import_export_screen.dart';
import 'staff_chats_screen.dart';
import 'staff_complaints_screen.dart';

/// Customer Service for staff: Complaints and Live chats, each shown only if
/// the signed-in user holds the permission (the admin holds all). The server
/// enforces the same rules; hiding a tab is only a convenience.
class ServiceHubScreen extends StatelessWidget {
  const ServiceHubScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final AppUser? user = context.watch<AuthProvider>().user;
    final tabs = <(String, Widget)>[
      if (user != null && user.can(Perm.complaintsView)) ('Complaints', const StaffComplaintsScreen()),
      if (user != null && user.can(Perm.chatSupport)) ('Live chat', const StaffChatsScreen()),
      if (user != null && user.isAdmin) ('Chat reports', const ChatReportScreen()),
      if (user != null && (user.can('reports.export') || user.can('products.import'))) ('Import / Export', const ImportExportScreen()),
    ];
    if (tabs.isEmpty) {
      return const EmptyState(
        icon: Icons.lock_outline,
        title: 'No access yet',
        message: 'Ask the shop admin to give your role the permissions you need.',
      );
    }
    if (tabs.length == 1) return tabs.first.$2;
    return DefaultTabController(
      length: tabs.length,
      child: Column(
        children: [
          TabBar(tabs: [for (final t in tabs) Tab(text: t.$1)]),
          Expanded(child: TabBarView(children: [for (final t in tabs) t.$2])),
        ],
      ),
    );
  }
}
