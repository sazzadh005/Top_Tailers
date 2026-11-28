import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/app_services.dart';
import '../../core/app_exception.dart';
import '../../core/theme.dart';
import '../../models/support.dart';
import '../../repositories/support_repository.dart';
import '../../widgets/app_image.dart';
import '../../widgets/common.dart';

/// Colour + label for a complaint status.
class ComplaintStatusPill extends StatelessWidget {
  const ComplaintStatusPill({super.key, required this.status});

  final ComplaintStatus status;

  @override
  Widget build(BuildContext context) {
    final color = switch (status) {
      ComplaintStatus.open => AppColors.info,
      ComplaintStatus.inProgress => AppColors.warning,
      ComplaintStatus.escalated => AppColors.danger,
      ComplaintStatus.solved => AppColors.success,
      ComplaintStatus.closed => AppColors.muted,
    };
    return Pill(label: complaintStatusLabel(status), color: color);
  }
}

/// A photo that is either already uploaded or still uploading in the background.
class PendingUpload {
  PendingUpload(this.localPath, this.future);

  final String localPath;
  final Future<ComplaintUpload> future;
  ComplaintUpload? result;
  String? error;
  bool get done => result != null;
}

/// Picks an image and starts uploading it IMMEDIATELY in the background, so the
/// person keeps working while it uploads. Returns null if nothing was picked.
Future<PendingUpload?> pickComplaintImage(BuildContext context, SupportRepository repo) async {
  final path = await pickImagePath(context);
  if (path == null) return null;
  late PendingUpload pending;
  final future = repo.uploadComplaintImage(path).then((u) {
    pending.result = u;
    return u;
  }).catchError((Object e) {
    pending.error = errorText(e);
    throw e;
  });
  pending = PendingUpload(path, future);
  // The error is surfaced through [pending.error]; avoid an unhandled-error crash.
  future.then<void>((_) {}, onError: (_) {});
  return pending;
}

/// Thumbnails for attachments being composed (with upload state and remove).
class PendingUploadStrip extends StatelessWidget {
  const PendingUploadStrip({super.key, required this.items, required this.onRemove});

  final List<PendingUpload> items;
  final ValueChanged<PendingUpload> onRemove;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      height: 84,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: items.length,
        separatorBuilder: (context, i) => const SizedBox(width: 8),
        itemBuilder: (context, i) {
          final p = items[i];
          return Stack(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: SizedBox(
                  width: 84,
                  height: 84,
                  child: AppImage(
                    source: p.localPath,
                    fallback: const ColoredBox(
                      color: AppColors.border,
                      child: Icon(Icons.image_outlined, color: AppColors.muted),
                    ),
                  ),
                ),
              ),
              if (!p.done && p.error == null)
                const Positioned.fill(
                  child: ColoredBox(
                    color: Color(0x66000000),
                    child: Center(
                      child: SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white),
                      ),
                    ),
                  ),
                ),
              if (p.error != null)
                const Positioned.fill(
                  child: ColoredBox(
                    color: Color(0x99C62828),
                    child: Center(child: Icon(Icons.error_outline, color: Colors.white)),
                  ),
                ),
              Positioned(
                top: 2,
                right: 2,
                child: InkWell(
                  onTap: () => onRemove(p),
                  child: const CircleAvatar(
                    radius: 11,
                    backgroundColor: Colors.black54,
                    child: Icon(Icons.close, size: 14, color: Colors.white),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Waits for every pending upload and returns the finished ones.
/// Throws [AppException] if any failed, so nothing is silently dropped.
Future<List<ComplaintUpload>> collectUploads(List<PendingUpload> items) async {
  final out = <ComplaintUpload>[];
  for (final p in items) {
    try {
      out.add(p.result ?? await p.future);
    } catch (e) {
      throw AppException(p.error ?? errorText(e));
    }
  }
  return out;
}

/// Read-only grid of uploaded attachments; tap to view larger.
class AttachmentGrid extends StatelessWidget {
  const AttachmentGrid({super.key, required this.attachments});

  final List<ComplaintAttachment> attachments;

  @override
  Widget build(BuildContext context) {
    if (attachments.isEmpty) return const SizedBox.shrink();
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final a in attachments)
          InkWell(
            onTap: () => showDialog<void>(
              context: context,
              builder: (_) => Dialog(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: InteractiveViewer(
                        child: AppImage(
                          source: a.url,
                          fit: BoxFit.contain,
                          fallback: const Padding(
                            padding: EdgeInsets.all(32),
                            child: Text('This image could not be loaded.'),
                          ),
                        ),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: () => launchUrl(Uri.parse(a.url), mode: LaunchMode.externalApplication),
                      icon: const Icon(Icons.download_outlined),
                      label: const Text('Open / download original'),
                    ),
                  ],
                ),
              ),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: SizedBox(
                width: 72,
                height: 72,
                child: AppImage(
                  source: a.url,
                  fallback: const ColoredBox(
                    color: AppColors.border,
                    child: Icon(Icons.broken_image_outlined, color: AppColors.muted),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// The repository, or null when running on demo data.
SupportRepository? supportRepo(BuildContext context) => context.read<AppServices>().support;

/// Asks for a line of text (reason, solution, note). Returns null if cancelled.
Future<String?> promptText(
  BuildContext context, {
  required String title,
  required String hint,
  String confirmLabel = 'Submit',
  int minLength = 3,
  int maxLength = 1000,
  String? initial,
}) {
  final controller = TextEditingController(text: initial);
  final formKey = GlobalKey<FormState>();
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Form(
        key: formKey,
        child: TextFormField(
          controller: controller,
          autofocus: true,
          maxLines: 4,
          minLines: 2,
          maxLength: maxLength,
          decoration: InputDecoration(hintText: hint),
          validator: (v) => (v ?? '').trim().length < minLength ? 'Please write at least $minLength characters.' : null,
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
        TextButton(
          onPressed: () {
            if (formKey.currentState!.validate()) Navigator.of(ctx).pop(controller.text.trim());
          },
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
}
