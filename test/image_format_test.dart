import 'package:flutter_test/flutter_test.dart';
import 'package:top_tailers_/data/supabase/cloudinary_uploader.dart';

void main() {
  test('recognises JPEG, PNG and WebP by content and rejects the rest', () {
    expect(detectImageFormat([0xFF, 0xD8, 0xFF, 0xE0, 0, 0]), 'jpeg');
    expect(detectImageFormat([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0]), 'png');
    expect(detectImageFormat([0x52, 0x49, 0x46, 0x46, 1, 2, 3, 4, 0x57, 0x45, 0x42, 0x50]), 'webp');
    expect(detectImageFormat('GIF89a....'.codeUnits), isNull);
    expect(detectImageFormat('%PDF-1.7 ....'.codeUnits), isNull);
    expect(detectImageFormat([0x52, 0x49, 0x46, 0x46, 1, 2, 3, 4, 0x57, 0x41, 0x56, 0x45]), isNull); // WAV
    expect(detectImageFormat(const []), isNull);
  });
}
