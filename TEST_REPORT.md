
## 2026-11-11 - UI refresh (no behaviour change)
Restyled through the theme (`lib/core/theme.dart`: larger radii, softer borders, pill nav indicator, themed
dialogs/sheets/tabs/chips/snackbars) and small touches in `lib/widgets/common.dart` and
`product_widgets.dart` (empty states, chips, info rows, brand mark, choice tiles, add-to-cart button).
No provider, repository, route or backend code changed. Not compiled here (no Flutter SDK): run
`flutter analyze && flutter test` before release.

## 2026-11-21 - UI/UX redesign (no behaviour change)
New: `lib/widgets/ui.dart` (design system: AdaptiveShell with sidebar on >=900px and floating nav on phones, StatCard,
Panel, ResponsiveWrap, MiniBarChart, HBarRow, AppSearchField, TableHeader, AuthLayout) and
`lib/screens/admin/admin_dashboard_screen.dart` (KPIs, 7-day orders chart, status distribution, needs-attention list,
recent orders - all computed from provider data).
Restructured: admin shell, customer shell, Home, Shop header, Product detail, Cart (two-column on wide), Orders
(admin table on wide), admin Products and Customers (tables on wide), Profile, Login/Register (split layout on wide),
Splash. Palette/shape tokens in `core/theme.dart`; shared EmptyState/BrandMark/product card restyled.
Dependencies: removed unused `cupertino_icons` (pubspec.yaml + pubspec.lock). No backend, provider, repository, model
or route change.
NOT compiled or run: the authoring environment has no Flutter SDK and no network. Only static checks were possible
(bracket balance, Dart lexer scan, identifier cross-check). Run `flutter pub get && flutter analyze && flutter test`
and exercise every screen at phone and desktop widths before release.

## 2026-11-26 - Users (managers), Complaints, Support chat
Backend: migrations 12-15, Edge functions `chat` and `admin-managers`, shared crypto. Flutter: Users tabs, manager
shell, complaint flow, staff queue, SLA settings, live chat. Executed here: SQL suites `backend/tests/pg/*`
(RBAC, complaints+SLA, no-manager, chat), `concurrency.sh`, Edge tests (50 passing). NOT executed here: any Dart
code (no Flutter SDK) incl. `test/support_features_test.dart`, the pglite `.mjs` suites, `payments_e2e.test.ts`
(needs `@electric-sql/pglite`). Run `flutter pub get && flutter analyze && flutter test` first.

## 2026-11-27 - Access control, chat lifecycle, complaint flow, import/export (migrations 16-19)
Executed here (Postgres 16 scratch DB, real migrations 1-19):
* `backend/tests/pg/run.sh`: 10_rbac, 20_complaints, 21_complaints_no_manager, 22_rbac_modules, 23_complaint_flow,
  24_import_export, 30_chat, 31_chat_report - all PASS.
* `concurrency.sh`: complaint ticket numbers, chat close race, inactivity race (12 concurrent sweeps + close) - PASS.
* `tests/edge/chat.test.ts` (tsx): 19/19 pass (restore, rollback, customer suspension, upload formats, manager import).
NOT executed: Dart/Flutter code (no SDK here: nothing compiled, the new screens and `test/*.dart` never ran);
pglite payment tests; anything against a real Supabase, AamarPay, SSLCommerz or Cloudinary project.
Unverified root causes: payment misredirect, Create Manager failure and "Unknown Upload Type" could not be reproduced
locally; they point to stale/misconfigured deployments. Guards and clearer errors were added; redeploy and check logs.
Known limits: CSV export = clipboard/data-URI (no file-save plugin); import = pasted CSV; chat export has metadata only;
manager restore creates a new sign-in; manager import rolls back by compensation, not one DB transaction.
