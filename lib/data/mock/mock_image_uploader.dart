import '../../models/uploaded_image.dart';
import '../../repositories/repositories.dart';

/// Demo uploader: nothing leaves the device. The local file path doubles as
/// the "URL" so picked images still display in demo mode.
class MockImageUploader implements ImageUploader {
  String _id(String path) => 'local/${path.split(RegExp(r'[\\/]')).last}';

  @override
  Future<UploadedImage> uploadProductImage(String localPath) async =>
      UploadedImage(url: localPath, publicId: _id(localPath));

  @override
  Future<UploadedImage> uploadAvatar(String localPath) async =>
      UploadedImage(url: localPath, publicId: _id(localPath));
}
