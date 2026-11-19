import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_exception.dart';
import '../../core/format.dart';
import '../../core/money.dart';
import '../../core/theme.dart';
import '../../domain/discount.dart';
import '../../models/product.dart';
import '../../models/voucher.dart';
import '../../providers/catalog_provider.dart';
import '../../providers/customers_provider.dart';
import '../../providers/load_state.dart';
import '../../providers/vouchers_provider.dart';
import '../../widgets/common.dart';
import '../../widgets/discount_editor.dart';

String _describeValue(Voucher v) =>
    v.kind == DiscountKind.percent ? '${v.value}% off' : '${formatMoney(v.value)} off';

bool _isExpired(Voucher v, DateTime now) {
  final e = v.expiresAt;
  return e != null && !now.isBefore(e);
}

String _productScope(Voucher v) {
  if (v.productIds.isNotEmpty) {
    final n = v.productIds.length;
    return '$n selected product${n == 1 ? '' : 's'}';
  }
  if (v.categories.isNotEmpty) return v.categories.join(', ');
  return 'All products';
}

String _customerScope(Voucher v) {
  if (v.customerIds.isEmpty) return 'All customers';
  final n = v.customerIds.length;
  return '$n selected customer${n == 1 ? '' : 's'}';
}

/// "Coupons" tab of the admin Discounts screen: create, edit, delete and
/// switch coupons Active/Inactive, with product and customer conditions.
class CouponsTab extends StatefulWidget {
  const CouponsTab({super.key});

  @override
  State<CouponsTab> createState() => _CouponsTabState();
}

class _CouponsTabState extends State<CouponsTab> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) context.read<VouchersProvider>().load();
    });
  }

  Future<void> _open([Voucher? existing]) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(builder: (_) => CouponFormScreen(existing: existing)),
    );
    if (saved == true && mounted) {
      showAppSnack(context, existing == null ? 'Coupon created' : 'Coupon updated');
    }
  }

  Future<void> _toggle(Voucher v, bool active) async {
    final provider = context.read<VouchersProvider>();
    try {
      await provider.setActive(v.code, active);
      if (mounted) showAppSnack(context, '${v.code} is now ${active ? 'active' : 'inactive'}');
    } catch (e) {
      if (mounted) showAppSnack(context, errorText(e), error: true);
    }
  }

  Future<void> _delete(Voucher v) async {
    final ok = await confirmDialog(
      context,
      title: 'Delete coupon ${v.code}?',
      message:
          'Customers will no longer be able to use it. Orders already placed keep the code they used. '
          'To pause a coupon instead, switch it to Inactive.',
      confirmLabel: 'Delete',
      destructive: true,
    );
    if (!ok || !mounted) return;
    final provider = context.read<VouchersProvider>();
    try {
      await provider.delete(v.code);
      if (mounted) showAppSnack(context, 'Coupon deleted');
    } catch (e) {
      if (mounted) showAppSnack(context, errorText(e), error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<VouchersProvider>();
    final now = DateTime.now();
    Widget body;
    if (provider.state == LoadState.loading && provider.vouchers.isEmpty) {
      body = const Center(child: CircularProgressIndicator());
    } else if (provider.state == LoadState.error && provider.vouchers.isEmpty) {
      body = ErrorState(
        message: provider.error ?? 'Could not load coupons.',
        onRetry: () => provider.load(),
      );
    } else if (provider.vouchers.isEmpty) {
      body = const EmptyState(
        icon: Icons.confirmation_number_outlined,
        title: 'No coupons yet',
        message: 'Tap "New coupon" to create the first one.',
      );
    } else {
      body = RefreshIndicator(
        onRefresh: () => provider.load(),
        child: ListView.separated(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
          itemCount: provider.vouchers.length,
          separatorBuilder: (context, index) => const SizedBox(height: 10),
          itemBuilder: (context, index) {
            final v = provider.vouchers[index];
            final expired = _isExpired(v, now);
            final label = !v.isActive ? 'Inactive' : (expired ? 'Expired' : 'Active');
            final color = !v.isActive
                ? AppColors.muted
                : (expired ? AppColors.danger : AppColors.success);
            final textTheme = Theme.of(context).textTheme;
            return Card(
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => _open(v),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 4, 12),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(v.code,
                                      overflow: TextOverflow.ellipsis,
                                      style: textTheme.titleMedium
                                          ?.copyWith(fontWeight: FontWeight.w800)),
                                ),
                                const SizedBox(width: 8),
                                Pill(label: label, color: color),
                              ],
                            ),
                            const SizedBox(height: 2),
                            Text('${v.title}  |  ${_describeValue(v)}',
                                maxLines: 2, overflow: TextOverflow.ellipsis),
                            const SizedBox(height: 6),
                            Text('Products: ${_productScope(v)}', style: textTheme.bodySmall),
                            Text('Customers: ${_customerScope(v)}', style: textTheme.bodySmall),
                            Text(
                              v.expiresAt == null
                                  ? 'No expiry date'
                                  : '${expired ? 'Expired' : 'Expires'} ${formatShortDate(v.expiresAt!)}',
                              style: textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                      Column(
                        children: [
                          Switch(
                            value: v.isActive,
                            activeThumbColor: AppColors.burgundy,
                            onChanged: (value) => _toggle(v, value),
                          ),
                          PopupMenuButton<String>(
                            tooltip: 'More',
                            onSelected: (value) => value == 'edit' ? _open(v) : _delete(v),
                            itemBuilder: (context) => const [
                              PopupMenuItem(value: 'edit', child: Text('Edit')),
                              PopupMenuItem(value: 'delete', child: Text('Delete')),
                            ],
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      );
    }
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: body,
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _open(),
        icon: const Icon(Icons.add),
        label: const Text('New coupon'),
      ),
    );
  }
}

enum _ProductScope { all, categories, products }

/// Create or edit one coupon.
class CouponFormScreen extends StatefulWidget {
  const CouponFormScreen({super.key, this.existing});

  final Voucher? existing;

  @override
  State<CouponFormScreen> createState() => _CouponFormScreenState();
}

class _CouponFormScreenState extends State<CouponFormScreen> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _code;
  late final TextEditingController _title;
  late final TextEditingController _value;
  late DiscountKind _kind;
  late bool _active;
  late bool _public;
  DateTime? _expiry;
  late _ProductScope _scope;
  late Set<String> _categories;
  late Set<String> _productIds;
  late bool _restrictCustomers;
  late Set<String> _customerIds;
  List<Product> _products = [];
  bool _busy = false;
  String? _scopeError;
  String? _customerError;

  bool get _isNew => widget.existing == null;

  @override
  void initState() {
    super.initState();
    final v = widget.existing;
    _code = TextEditingController(text: v?.code ?? '');
    _title = TextEditingController(text: v?.title ?? '');
    _kind = v?.kind ?? DiscountKind.percent;
    _value = TextEditingController(
      text: v == null
          ? ''
          : (v.kind == DiscountKind.percent ? '${v.value}' : Money.toInput(v.value)),
    );
    _active = v?.isActive ?? true;
    _public = v?.isPublic ?? false;
    _expiry = v?.expiresAt;
    _categories = {...?v?.categories};
    _productIds = {...?v?.productIds};
    _scope = _productIds.isNotEmpty
        ? _ProductScope.products
        : (_categories.isNotEmpty ? _ProductScope.categories : _ProductScope.all);
    _customerIds = {...?v?.customerIds};
    _restrictCustomers = _customerIds.isNotEmpty;
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadProducts());
  }

  @override
  void dispose() {
    _code.dispose();
    _title.dispose();
    _value.dispose();
    super.dispose();
  }

  Future<void> _loadProducts() async {
    final catalog = context.read<CatalogProvider>();
    try {
      final list = await catalog.fetchPickerProducts();
      if (mounted) setState(() => _products = list);
    } catch (_) {
      // The picker retries when opened.
    }
  }

  Future<void> _pickExpiry() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _expiry ?? now.add(const Duration(days: 30)),
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: DateTime(now.year + 5),
    );
    if (picked != null && mounted) {
      // Valid through the end of the chosen day.
      setState(() => _expiry = DateTime(picked.year, picked.month, picked.day, 23, 59, 59));
    }
  }

  Future<void> _pickProducts() async {
    if (_products.isEmpty) await _loadProducts();
    if (!mounted) return;
    final result = await _showPicker(
      title: 'Select products',
      options: [
        for (final p in _products) _PickOption(p.id, p.productName, '${p.code}  |  ${p.category}'),
      ],
      initial: _productIds,
      emptyText: 'No products found.',
    );
    if (result != null) setState(() => _productIds = result);
  }

  Future<void> _pickCustomers() async {
    final customers = context.read<CustomersProvider>().customers;
    final result = await _showPicker(
      title: 'Select customers',
      options: [for (final c in customers) _PickOption(c.id, c.name, c.email)],
      initial: _customerIds,
      emptyText: 'No customers yet.',
    );
    if (result != null) setState(() => _customerIds = result);
  }

  Future<Set<String>?> _showPicker({
    required String title,
    required List<_PickOption> options,
    required Set<String> initial,
    required String emptyText,
  }) {
    return showModalBottomSheet<Set<String>>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _PickerSheet(
        title: title,
        options: options,
        initial: initial,
        emptyText: emptyText,
      ),
    );
  }

  Future<void> _save() async {
    FocusScope.of(context).unfocus();
    final formOk = _formKey.currentState!.validate();
    String? scopeError;
    if (_scope == _ProductScope.categories && _categories.isEmpty) {
      scopeError = 'Choose at least one category.';
    }
    if (_scope == _ProductScope.products && _productIds.isEmpty) {
      scopeError = 'Select at least one product.';
    }
    final customerError =
        _restrictCustomers && _customerIds.isEmpty ? 'Select at least one customer.' : null;
    setState(() {
      _scopeError = scopeError;
      _customerError = customerError;
    });
    if (!formOk || scopeError != null || customerError != null) return;

    final value = parseDiscountValue(_kind, _value.text);
    if (value == null) return;
    final code = _code.text.trim().toUpperCase();
    final voucher = Voucher(
      code: code,
      title: _title.text.trim().isEmpty ? code : _title.text.trim(),
      kind: _kind,
      value: value,
      expiresAt: _expiry,
      categories: _scope == _ProductScope.categories ? _categories : const {},
      productIds: _scope == _ProductScope.products ? _productIds : const {},
      customerIds: _restrictCustomers ? _customerIds : const {},
      isActive: _active,
      // A coupon limited to chosen customers is never advertised to everyone.
      isPublic: _public && !_restrictCustomers,
    );

    final provider = context.read<VouchersProvider>();
    final navigator = Navigator.of(context);
    setState(() => _busy = true);
    try {
      await provider.save(voucher, isNew: _isNew);
      navigator.pop(true);
    } catch (e) {
      if (mounted) {
        showAppSnack(context, errorText(e), error: true);
        setState(() => _busy = false);
      }
    }
  }

  String _productName(String id) {
    for (final p in _products) {
      if (p.id == id) return p.productName;
    }
    return 'Product';
  }

  String _customerName(String id) {
    return context.read<CustomersProvider>().byId(id)?.name ?? 'Customer';
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final sectionStyle = textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800);
    return Scaffold(
      appBar: AppBar(title: Text(_isNew ? 'New coupon' : 'Edit coupon')),
      body: SafeArea(
        child: Form(
          key: _formKey,
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              TextFormField(
                controller: _code,
                enabled: _isNew,
                textCapitalization: TextCapitalization.characters,
                decoration: InputDecoration(
                  labelText: 'Coupon code',
                  helperText: _isNew
                      ? '3-24 letters, numbers, - or _'
                      : 'The code cannot be changed. Create a new coupon for a new code.',
                ),
                validator: (text) {
                  final t = (text ?? '').trim().toUpperCase();
                  return RegExp(r'^[A-Z0-9_-]{3,24}$').hasMatch(t)
                      ? null
                      : 'Use 3-24 letters, numbers, - or _';
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _title,
                decoration: const InputDecoration(
                  labelText: 'Title (shown to customers)',
                  hintText: 'e.g. Eid offer: 10% off',
                ),
                maxLength: 60,
              ),
              const SizedBox(height: 8),
              Text('Discount', style: sectionStyle),
              const SizedBox(height: 8),
              DiscountEditor(
                kind: _kind,
                valueController: _value,
                onKindChanged: (k) => setState(() {
                  _kind = k;
                  _value.clear();
                }),
              ),
              const SizedBox(height: 16),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.event_outlined),
                title: Text(_expiry == null ? 'No expiry date' : 'Valid until ${formatShortDate(_expiry!)}'),
                subtitle: const Text('Optional'),
                onTap: _pickExpiry,
                trailing: _expiry == null
                    ? const Icon(Icons.chevron_right)
                    : IconButton(
                        tooltip: 'Remove expiry date',
                        icon: const Icon(Icons.close),
                        onPressed: () => setState(() => _expiry = null),
                      ),
              ),
              const Divider(),
              const SizedBox(height: 8),
              Text('Applies to products', style: sectionStyle),
              const SizedBox(height: 8),
              SegmentedButton<_ProductScope>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: _ProductScope.all, label: Text('All')),
                  ButtonSegment(value: _ProductScope.categories, label: Text('Categories')),
                  ButtonSegment(value: _ProductScope.products, label: Text('Products')),
                ],
                selected: {_scope},
                onSelectionChanged: (s) => setState(() {
                  _scope = s.first;
                  _scopeError = null;
                }),
              ),
              const SizedBox(height: 8),
              if (_scope == _ProductScope.all)
                Text('Every product without its own discount is eligible.', style: textTheme.bodySmall),
              if (_scope == _ProductScope.categories)
                Wrap(
                  spacing: 8,
                  children: [
                    for (final c in kCategories)
                      FilterChip(
                        label: Text(c),
                        selected: _categories.contains(c),
                        onSelected: (on) => setState(() {
                          on ? _categories.add(c) : _categories.remove(c);
                          _scopeError = null;
                        }),
                      ),
                  ],
                ),
              if (_scope == _ProductScope.products) ...[
                Wrap(
                  spacing: 8,
                  children: [
                    for (final id in _productIds)
                      InputChip(
                        label: Text(_productName(id)),
                        onDeleted: () => setState(() => _productIds.remove(id)),
                      ),
                  ],
                ),
                OutlinedButton.icon(
                  onPressed: _pickProducts,
                  icon: const Icon(Icons.inventory_2_outlined),
                  label: Text(_productIds.isEmpty ? 'Select products' : 'Change products'),
                ),
              ],
              if (_scopeError != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(_scopeError!, style: const TextStyle(color: AppColors.danger)),
                ),
              const SizedBox(height: 12),
              const Divider(),
              const SizedBox(height: 8),
              Text('Available to customers', style: sectionStyle),
              const SizedBox(height: 8),
              SegmentedButton<bool>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: false, label: Text('All customers')),
                  ButtonSegment(value: true, label: Text('Selected customers')),
                ],
                selected: {_restrictCustomers},
                onSelectionChanged: (s) => setState(() {
                  _restrictCustomers = s.first;
                  _customerError = null;
                }),
              ),
              if (_restrictCustomers) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final id in _customerIds)
                      InputChip(
                        label: Text(_customerName(id)),
                        onDeleted: () => setState(() => _customerIds.remove(id)),
                      ),
                  ],
                ),
                OutlinedButton.icon(
                  onPressed: _pickCustomers,
                  icon: const Icon(Icons.people_outline),
                  label: Text(_customerIds.isEmpty ? 'Select customers' : 'Change customers'),
                ),
              ],
              if (_customerError != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(_customerError!, style: const TextStyle(color: AppColors.danger)),
                ),
              const SizedBox(height: 12),
              const Divider(),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                activeThumbColor: AppColors.burgundy,
                title: const Text('Active'),
                subtitle: const Text('Inactive coupons cannot be used at checkout.'),
                value: _active,
                onChanged: (v) => setState(() => _active = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                activeThumbColor: AppColors.burgundy,
                title: const Text('Show as an offer on the home screen'),
                subtitle: Text(_restrictCustomers
                    ? 'Not available for coupons limited to selected customers.'
                    : 'Customers see the code without typing it.'),
                value: _public && !_restrictCustomers,
                onChanged: _restrictCustomers ? null : (v) => setState(() => _public = v),
              ),
              const SizedBox(height: 8),
              Text(
                'A coupon never applies to items that already have a product discount, '
                'and it does not stack with a customer discount: the larger one is used.',
                style: textTheme.bodySmall,
              ),
              const SizedBox(height: 16),
              PrimaryButton(
                label: _isNew ? 'Create coupon' : 'Save changes',
                busy: _busy,
                onPressed: _save,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PickOption {
  const _PickOption(this.id, this.title, this.subtitle);

  final String id;
  final String title;
  final String subtitle;
}

class _PickerSheet extends StatefulWidget {
  const _PickerSheet({
    required this.title,
    required this.options,
    required this.initial,
    required this.emptyText,
  });

  final String title;
  final List<_PickOption> options;
  final Set<String> initial;
  final String emptyText;

  @override
  State<_PickerSheet> createState() => _PickerSheetState();
}

class _PickerSheetState extends State<_PickerSheet> {
  late final Set<String> _selected = {...widget.initial};
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final q = _query.trim().toLowerCase();
    final shown = [
      for (final o in widget.options)
        if (q.isEmpty ||
            o.title.toLowerCase().contains(q) ||
            o.subtitle.toLowerCase().contains(q))
          o,
    ];
    final height = MediaQuery.of(context).size.height * 0.8;
    final bottom = MediaQuery.of(context).viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: bottom),
      child: SizedBox(
        height: height,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(widget.title,
                        style: Theme.of(context)
                            .textTheme
                            .titleLarge
                            ?.copyWith(fontWeight: FontWeight.w800)),
                  ),
                  Text('${_selected.length} selected'),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextField(
                onChanged: (v) => setState(() => _query = v),
                decoration: const InputDecoration(
                  hintText: 'Search',
                  prefixIcon: Icon(Icons.search),
                ),
              ),
            ),
            Expanded(
              child: shown.isEmpty
                  ? Center(child: Text(widget.options.isEmpty ? widget.emptyText : 'No matches.'))
                  : ListView.builder(
                      itemCount: shown.length,
                      itemBuilder: (context, index) {
                        final o = shown[index];
                        return CheckboxListTile(
                          value: _selected.contains(o.id),
                          activeColor: AppColors.burgundy,
                          title: Text(o.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text(o.subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
                          onChanged: (on) => setState(() {
                            on == true ? _selected.add(o.id) : _selected.remove(o.id);
                          }),
                        );
                      },
                    ),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: PrimaryButton(
                label: 'Done',
                onPressed: () => Navigator.of(context).pop(_selected),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
