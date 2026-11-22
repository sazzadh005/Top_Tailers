import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

/// Shows an image from a web URL (Cloudinary) or a local file (a photo just
/// picked, before it is uploaded, or demo mode).
class AppImage extends StatelessWidget {
  const AppImage({
    super.key,
    required this.source,
    this.fit = BoxFit.cover,
    this.width,
    this.height,
    this.fallback,
  });

  final String source;
  final BoxFit fit;
  final double? width;
  final double? height;

  /// Shown when loading fails (offline, deleted asset).
  final Widget? fallback;

  static bool isRemote(String s) => s.startsWith('http://') || s.startsWith('https://');

  /// On the web a freshly picked image is a `blob:` URL, which Image.network can show;
  /// dart:io File does not exist there.
  static bool _isNetworkLike(String s) => isRemote(s) || (kIsWeb && s.startsWith('blob:'));

  @override
  Widget build(BuildContext context) {
    final fb = fallback ?? const SizedBox.shrink();
    if (_isNetworkLike(source)) {
      return Image.network(
        source,
        fit: fit,
        width: width,
        height: height,
        errorBuilder: (context, error, stackTrace) => fb,
        loadingBuilder: (context, child, progress) => progress == null
            ? child
            : const Center(
                child: SizedBox(height: 22, width: 22, child: CircularProgressIndicator(strokeWidth: 2)),
              ),
      );
    }
    if (kIsWeb) return fb; // no local files on the web
    return Image.file(
      File(source),
      fit: fit,
      width: width,
      height: height,
      errorBuilder: (context, error, stackTrace) => fb,
    );
  }
}
