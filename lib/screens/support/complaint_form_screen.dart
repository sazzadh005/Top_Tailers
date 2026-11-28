import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_exception.dart';
import '../../core/format.dart';
import '../../core/theme.dart';
import '../../models/support.dart';
import '../../providers/complaints_provider.dart';
import '../../widgets/common.dart';
import 'support_widgets.dart';

/// Raise a complaint on one page: Category -> Subcategory (disabled until a category is chosen, and reset
/// whenever the category changes) -> description (700 characters) -> one date-and-time -> optional photos.
/// Everything typed stays put while the person moves around; leaving asks before discarding.
/// Staff with complaints.create can raise one on a customer's behalf ([onBehalf]).
class ComplaintFormScreen extends StatefulWidget {
  const ComplaintFormScreen({super.key, this.onBehalf = false});

  final bool onBehalf;

  @override
  State<ComplaintFormScreen> createState() => _ComplaintFormScreenState();
}

class _ComplaintFormScreenState extends State<ComplaintFormScreen> {
  final _key = GlobalKey<FormState>();
  final _subject = TextEditingController();
  final _description = TextEditingController();

  ComplaintCategory? _category;
  ComplaintSubcategory? _subcategory;
  DateTime? _incidentAt;
  CustomerLookup? _customer;
  final _customerQuery = TextEditingController();
  List<CustomerLookup> _found = const [];
  bool _searching = false;
  int _searchSeq = 0;
  final List<PendingUpload> _uploads = [];
  bool _busy = false;
  bool _loading = true;
  String? _loadError;

  static const int _maxPhotos = 5;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadCategories());
  }

  @override
  void dispose() {
    _subject.dispose();
    _description.dispose();
    _customerQuery.dispose();
    super.dispose();
  }

  Future<void> _loadCategories() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      await context.read<ComplaintsProvider>().loadCategories();
      if (mounted) setState(() => _loading = false);
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _loadError = errorText(e);
        });
      }
    }
  }

  bool get _dirty =>
      _category != null || _subject.text.isNotEmpty || _description.text.isNotEmpty || _incidentAt != null || _uploads.isNotEmpty;

  /// One picker: date first, then time, stored as a single value.
  Future<void> _pickWhen() async {
    final now = DateTime.now();
    final d = await showDatePicker(
      context: context,
      initialDate: _incidentAt ?? now,
      firstDate: now.subtract(const Duration(days: 365)),
      lastDate: now,
    );
    if (d == null || !mounted) return;
    final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(_incidentAt ?? now));
    if (t == null || !mounted) return;
    setState(() => _incidentAt = DateTime(d.year, d.month, d.day, t.hour, t.minute));
  }

  Future<void> _search(String q) async {
    final seq = ++_searchSeq;
    if (q.trim().length < 2) {
      setState(() => _found = const []);
      return;
    }
    setState(() => _searching = true);
    try {
      final r = await supportRepo(context)?.searchCustomers(q.trim()) ?? const <CustomerLookup>[];
      if (mounted && seq == _searchSeq) setState(() => _found = r);
    } catch (e) {
      if (mounted) showAppSnack(context, errorText(e), error: true);
    } finally {
      if (mounted && seq == _searchSeq) setState(() => _searching = false);
    }
  }

  Future<void> _addPhoto() async {
    if (_uploads.length >= _maxPhotos) {
      showAppSnack(context, 'You can attach up to $_maxPhotos photos.', error: true);
      return;
    }
    final repo = supportRepo(context);
    if (repo == null) return;
    final p = await pickComplaintImage(context, repo);
    if (p == null || !mounted) return;
    setState(() => _uploads.add(p));
    // Refresh the thumbnail state when the background upload finishes.
    p.future.then<void>((_) {
      if (mounted) setState(() {});
    }, onError: (_) {
      if (mounted) {
        setState(() {});
        showAppSnack(context, p.error ?? 'A photo could not be uploaded.', error: true);
      }
    });
  }

  Future<void> _submit() async {
    if (_busy) return;
    if (widget.onBehalf && _customer == null) {
      showAppSnack(context, 'Choose the customer this complaint is for.', error: true);
      return;
    }
    if (_category == null || _subcategory == null) {
      showAppSnack(context, 'Please choose a category and subcategory.', error: true);
      return;
    }
    if (!_key.currentState!.validate()) return;
    final at = _incidentAt;
    if (at == null) {
      showAppSnack(context, 'Please choose when it happened (date and time).', error: true);
      return;
    }
    if (at.isAfter(DateTime.now())) {
      showAppSnack(context, 'The incident time cannot be in the future.', error: true);
      return;
    }
    setState(() => _busy = true);
    try {
      final files = await collectUploads(_uploads);
      if (!mounted) return;
      final c = await context.read<ComplaintsProvider>().submit(
            categoryId: _category!.id,
            subcategoryId: _subcategory!.id,
            subject: _subject.text,
            description: _description.text,
            incidentAt: at,
            customerId: widget.onBehalf ? _customer!.id : null,
            attachments: files,
          );
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          title: const Text('Complaint received'),
          content: Text(widget.onBehalf
              ? 'Ticket ${c.ticketNo} was raised for ${_customer!.name}. They will be notified.'
              : 'Your ticket number is ${c.ticketNo}. We will update you here as it progresses.'),
          actions: [TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('OK'))],
        ),
      );
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        showAppSnack(context, errorText(e), error: true);
      }
    }
  }

  Future<bool> _confirmLeave() async {
    if (!_dirty || _busy) return true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Discard this complaint?'),
        content: const Text('What you entered will be lost.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Keep editing')),
          TextButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Discard')),
        ],
      ),
    );
    return ok ?? false;
  }

  @override
  Widget build(BuildContext context) {
    final cats = context.watch<ComplaintsProvider>().categories;
    return PopScope(
      canPop: !_dirty || _busy,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final nav = Navigator.of(context);
        if (await _confirmLeave()) nav.pop();
      },
      child: Scaffold(
        appBar: AppBar(title: Text(widget.onBehalf ? 'Complaint for a customer' : 'Raise a complaint')),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : _loadError != null
                ? ErrorState(message: _loadError!, onRetry: _loadCategories)
                : _form(cats),
      ),
    );
  }

  Widget _customerPicker() {
    final c = _customer;
    if (c != null) {
      return Card(
        child: ListTile(
          leading: const Icon(Icons.person_outline),
          title: Text(c.name, style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text([c.phone, c.email].where((e) => e.isNotEmpty).join(' - ')),
          trailing: TextButton(onPressed: () => setState(() => _customer = null), child: const Text('Change')),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _customerQuery,
          decoration: InputDecoration(
            labelText: 'Customer (name, phone or email)',
            prefixIcon: const Icon(Icons.search),
            suffixIcon: _searching
                ? const Padding(padding: EdgeInsets.all(12), child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)))
                : null,
          ),
          onChanged: _search,
        ),
        for (final f in _found)
          ListTile(
            title: Text(f.name),
            subtitle: Text([f.phone, f.email].where((e) => e.isNotEmpty).join(' - ')),
            onTap: () => setState(() {
              _customer = f;
              _found = const [];
            }),
          ),
      ],
    );
  }

  Widget _form(List<ComplaintCategory> cats) {
    final at = _incidentAt;
    final subs = _category?.subcategories ?? const <ComplaintSubcategory>[];
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (widget.onBehalf) ...[
          _customerPicker(),
          const SizedBox(height: 12),
        ],
        DropdownButtonFormField<ComplaintCategory>(
          value: _category,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Category'),
          items: [for (final c in cats) DropdownMenuItem(value: c, child: Text(c.name))],
          onChanged: (c) => setState(() {
            _category = c;
            _subcategory = null;   // a different category means different subcategories
          }),
        ),
        const SizedBox(height: 12),
        DropdownButtonFormField<ComplaintSubcategory>(
          key: ValueKey('sub-${_category?.id}'),   // rebuilt on category change so the old value cannot linger
          value: _subcategory,
          isExpanded: true,
          decoration: InputDecoration(labelText: 'Subcategory', helperText: _category == null ? 'Choose a category first' : null),
          items: [for (final s in subs) DropdownMenuItem(value: s, child: Text(s.name))],
          onChanged: _category == null ? null : (s) => setState(() => _subcategory = s),
        ),
        const SizedBox(height: 16),
        Form(
          key: _key,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextFormField(
                controller: _subject,
                maxLength: 120,
                decoration: const InputDecoration(labelText: 'Subject'),
                validator: (v) {
                  final n = (v ?? '').trim().length;
                  return n < 3 || n > 120 ? 'Enter a short subject (3 to 120 characters).' : null;
                },
              ),
              const SizedBox(height: 8),
              TextFormField(
                controller: _description,
                maxLength: 700,
                minLines: 4,
                maxLines: 8,
                decoration: const InputDecoration(labelText: 'Details', alignLabelWithHint: true),
                onChanged: (_) => setState(() {}),
                validator: (v) {
                  final n = (v ?? '').trim().length;
                  return n < 10 || n > 700 ? 'Describe the problem in 10 to 700 characters.' : null;
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
          onPressed: _pickWhen,
          icon: const Icon(Icons.event_outlined, size: 18),
          label: Text(at == null ? 'Incident Date & Time' : formatDateTime(at)),
        ),
        if (at != null && at.isAfter(DateTime.now()))
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text('The time cannot be in the future.', style: TextStyle(color: AppColors.danger)),
          ),
        const SizedBox(height: 16),
        Row(
          children: [
            Text('Photos / screenshots (JPG, PNG, WebP)', style: Theme.of(context).textTheme.titleSmall),
            const Spacer(),
            TextButton.icon(
              onPressed: _busy ? null : _addPhoto,
              icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
              label: Text('Add (${_uploads.length}/$_maxPhotos)'),
            ),
          ],
        ),
        PendingUploadStrip(
          items: _uploads,
          onRemove: (p) => setState(() => _uploads.remove(p)),
        ),
        const SizedBox(height: 20),
        PrimaryButton(label: 'Submit complaint', busy: _busy, onPressed: _submit),
      ],
    );
  }
}
