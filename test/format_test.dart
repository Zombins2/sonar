// Counts and sizes as the app writes them.
import 'package:flutter_test/flutter_test.dart';
import 'package:sonar/ui/widgets/common.dart';

void main() {
  test('one song, not one songs', () {
    expect(countOf(0, 'song'), '0 songs');
    expect(countOf(1, 'song'), '1 song');
    expect(countOf(2, 'album'), '2 albums');
    expect(countOf(3, 'copy', 'copies'), '3 copies');
  });

  test("a size's unit never wraps away from its number", () {
    expect(formatBytes(512), '512 B');
    expect(formatBytes(3 * 1024 * 1024 + 400 * 1024), '3.4 MB');
    expect(formatBytes(5 << 30), '5.00 GB');
    for (final b in [1, 2048, 9 << 20, 3 << 30]) {
      expect(formatBytes(b), isNot(contains(' ')));
    }
  });
}
