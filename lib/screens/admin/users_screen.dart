import 'package:flutter/material.dart';

import 'admin_customers_screen.dart';
import 'managers_tab.dart';

/// The former "Customers" section, now "Users": the existing customer
/// management (unchanged, including Deleted accounts) next to Shop Managers.
class UsersScreen extends StatelessWidget {
  const UsersScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return const DefaultTabController(
      length: 2,
      child: Column(
        children: [
          TabBar(
            tabs: [
              Tab(text: 'Customers'),
              Tab(text: 'Shop Managers'),
            ],
          ),
          Expanded(
            child: TabBarView(
              children: [
                AdminCustomersScreen(),
                ManagersTab(),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
