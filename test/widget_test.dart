import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:sarvam/constant/companies.dart';

/// The splash, login, OTP and MPIN screens fall back to the company logo
/// bundled in the app when the server's branding logo can't be loaded, so
/// every company's logo must be packaged and be a real PNG.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const pngSignature = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];

  for (final name in Companies.names) {
    test('$name logo is bundled and is a PNG', () async {
      final path = Companies.logoFor(name);
      final data = await rootBundle.load(path);
      final bytes = data.buffer.asUint8List();

      expect(bytes.length, greaterThan(pngSignature.length));
      expect(bytes.sublist(0, pngSignature.length), pngSignature);
    });
  }

  test('Sarvam uses the Sarvam Trust logo', () {
    expect(Companies.logoFor('Sarvam'), 'assets/icon/Sarvam_01.png');
    expect(Companies.logoForUrl('https://sarvam.nidhimfi.com'),
        'assets/icon/Sarvam_01.png');
  });
}
