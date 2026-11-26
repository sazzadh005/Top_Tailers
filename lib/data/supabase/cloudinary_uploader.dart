import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart' show XFile;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/app_exception.dart';
import '../../models/uploaded_image.dart';
import '../../repositories/repositories.dart';
import 'error_mapper.dart';

/// Uploads to Cloudinary using a SERVER-SIGNED ticket (function
/// `cloudinary-sign`). The app never holds the API secret and cannot choose
/// the public id, so it cannot overwrite someone else's image. Replaces the
/// previous unsigned-preset upload.
class CloudinaryUploader implements ImageUploader {
  CloudinaryUploader(this._client, {http.Client? httpClient}) : _http = httpClient ?? http.Client();

  final SupabaseClient _client;
  final http.Client _http;

  static const int maxBytes = 5 * 1024 * 1024;

  @override
  Future<UploadedImage> uploadProductImage(String localPath) => _upload(localPath, 'product');

  @override
  Future<UploadedImage> uploadAvatar(String localPath) => _upload(localPath, 'avatar');

  /// Complaint screenshots/photos (not part of [ImageUploader]: only the
  /// Supabase backend has complaints).
  Future<UploadedImage> uploadComplaintImage(String localPath) => _upload(localPath, 'complaint');

  Future<UploadedImage> _upload(String path, String scope) async {
    // Ask the server for the signed ticket while the file is being read: the two
    // round trips used to run one after the other.
    final ticketFuture = _client.functions.invoke('cloudinary-sign', body: {'scope': scope});
    // If reading fails below we return early; make sure the ticket request's error is not unhandled.
    ticketFuture.then<void>((_) {}, onError: (_) {});

    // XFile reads a file path on mobile and a blob: URL on the web (dart:io File cannot).
    final Uint8List bytes;
    try {
      bytes = await XFile(path).readAsBytes();
    } catch (_) {
      throw AppException('Could not read the selected image. Please choose it again.');
    }
    if (bytes.length > maxBytes) {
      throw AppException('Image is too large. Please choose one under 5 MB.');
    }
    try {
      final res = await ticketFuture;
      final t = res.data;
      if (t is! Map) throw AppException('Could not prepare the upload. Please try again.');

      final overwrite = t['overwrite'] == true;
      final request = http.MultipartRequest('POST', Uri.parse(t['uploadUrl'] as String))
        ..fields.addAll({
          'api_key': '${t['apiKey']}',
          'timestamp': '${t['timestamp']}',
          'signature': '${t['signature']}',
          'public_id': '${t['publicId']}',
          'allowed_formats': '${t['allowedFormats']}',
          'overwrite': '$overwrite',
          if (overwrite) 'invalidate': 'true',
        })
        ..files.add(http.MultipartFile.fromBytes('file', bytes, filename: 'upload'));

      final streamed = await _http.send(request).timeout(const Duration(seconds: 60));
      final response = await http.Response.fromStream(streamed);
      final body = jsonDecode(response.body);
      if (response.statusCode != 200 || body is! Map || body['secure_url'] is! String) {
        throw AppException('Image upload failed. Please try again.');
      }
      // Defence in depth: the asset must be the one the server authorised.
      if (body['public_id'] != t['publicId']) {
        throw AppException('Image upload failed. Please try again.');
      }
      return UploadedImage(url: body['secure_url'] as String, publicId: body['public_id'] as String);
    } catch (e) {
      throw appExceptionFrom(e);
    }
  }
}
