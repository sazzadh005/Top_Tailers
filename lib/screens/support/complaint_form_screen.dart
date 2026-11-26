import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_exception.dart';
import '../../core/format.dart';
import '../../core/theme.dart';
import '../../models/support.dart';
import '../../providers/complaints_provider.dart';
import '../../widgets/common.dart';
import 'support_widgets.dart';

/// Raise a complaint: Category (required) → Subcategory (required) → details,
/// incident date & time, optional photos → submit. Photos start uploading the
/// moment they are picked, so Submit is quick.
class ComplaintFormScreen extends StatefulWidget {
  const ComplaintFormScreen({super.key});

  @override
  State<ComplaintFormScreen> createState() => _ComplaintFormScreenState();
}

class _ComplaintFormScreenState extends State<ComplaintFormScreen> {
  final _key = GlobalKey<FormState>();
  final _subject = TextEditingController();
  final _description = TextEditingController();

  ComplaintCategory? _category;
  ComplaintSubcategory? _subcategory;
  DateTime? _incidentDate;
  TimeOfDay? _incidentTime;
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

  DateTime? get _incidentAt {
    final d = _incidentDate;
    final t = _incidentTime;
    if (d == null || t == null) return null;
    return DateTime(d.year, d.month, d.day, t.hour, t.minute);
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final d = await showDatePicker(
      context: context,
      initialDate: _incidentDate ?? now,
      firstDate: now.subtract(const Duration(days: 365)),
      lastDate: now,
    );
    if (d != null && mounted) setState(() => _incidentDate = d);
  }

  Future<void> _pickTime() async {
    final t = await showTimePicker(context: context, initialTime: _incidentTime ?? TimeOfDay.now());
    if (t != null && mounted) setState(() => _incidentTime = t);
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
    if (_category == null || _subcategory == null) {
      showAppSnack(context, 'Please choose a category and subcategory.', error: true);
      return;
    }
    if (!_key.currentState!.validate()) return;
    final at = _incidentAt;
    if (at == null) {
      showAppSnack(context, 'Please enter when it happened (date and time).', error: true);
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
            attachments: files,
          );
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          title: const Text('Complaint received'),
          content: Text('Your ticket number is ${c.ticketNo}. We will update you here as it progresses.'),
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

  @override
  Widget build(BuildContext context) {
    final cats = context.watch<ComplaintsProvider>().categories;
    return Scaffold(
      appBar: AppBar(title: const Text('Raise a complaint')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _loadError != null
              ? ErrorState(message: _loadError!, onRetry: _loadCategories)
              : _category == null
                  ? _pickCategory(cats)
                  : _subcategory == null
                      ? _pickSubcategory(_category!)
                      : _details(),
    );
  }

  Widget _pickCategory(List<ComplaintCategory> cats) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text('What is your complaint about?', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 4),
        const Text('Step 1 of 3 - choose a category', style: TextStyle(color: AppColors.muted)),
        const SizedBox(height: 12),
        for (final c in cats)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Card(
              child: ListTile(
                title: Text(c.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => setState(() => _category = c),
              ),
            ),
          ),
      ],
    );
  }

  Widget _pickSubcategory(ComplaintCategory c) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        TextButton.icon(
          onPressed: () => setState(() => _category = null),
          icon: const Icon(Icons.arrow_back, size: 18),
          label: Text(c.name),
        ),
        Text('What best describes the problem?', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 4),
        const Text('Step 2 of 3 - choose a subcategory', style: TextStyle(color: AppColors.muted)),
        const SizedBox(height: 12),
        for (final s in c.subcategories)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Card(
              child: ListTile(
                title: Text(s.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => setState(() => _subcategory = s),
              ),
            ),
          ),
      ],
    );
  }

  Widget _details() {
    final at = _incidentAt;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            Expanded(
              child: Wrap(spacing: 6, runSpacing: 4, children: [
                Pill(label: _category!.name, color: AppColors.burgundy),
                Pill(label: _subcategory!.name, color: AppColors.info),
              ]),
            ),
            TextButton(
              onPressed: () => setState(() {
                _subcategory = null;
                _category = null;
              }),
              child: const Text('Change'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text('Step 3 of 3 - tell us what happened', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 12),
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
                maxLength: 2000,
                minLines: 4,
                maxLines: 8,
                decoration: const InputDecoration(labelText: 'Details', alignLabelWithHint: true),
                validator: (v) {
                  final n = (v ?? '').trim().length;
                  return n < 10 || n > 2000 ? 'Describe the problem in 10 to 2000 characters.' : null;
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Text('When did it happen?', style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                onPressed: _pickDate,
                icon: const Icon(Icons.event_outlined, size: 18),
                label: Text(_incidentDate == null ? 'Date' : formatShortDate(_incidentDate!)),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                onPressed: _pickTime,
                icon: const Icon(Icons.schedule_outlined, size: 18),
                label: Text(_incidentTime == null ? 'Time' : _incidentTime!.format(context)),
              ),
            ),
          ],
        ),
        if (at != null && at.isAfter(DateTime.now()))
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text('The time cannot be in the future.', style: TextStyle(color: AppColors.danger)),
          ),
        const SizedBox(height: 16),
        Row(
          children: [
            Text('Photos / screenshots', style: Theme.of(context).textTheme.titleSmall),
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
