// Sonar Connect from the TV: a TV can't join Tailscale, so it reaches the
// relay at the server's home-network address, and shows up as a TV.
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sonar/connect/connect_client.dart';
import 'package:sonar/core/platform.dart';
import 'package:sonar/data/db/database.dart';
import 'package:sonar/state/providers.dart';
import 'package:sonar/ui/widgets/device_picker.dart';

void main() {
  group("the relay's address", () {
    test('from the home network, the server address on the relay port', () {
      expect(connectBaseFor('http://192.168.1.20:4533').toString(), 'http://192.168.1.20:$connectPort');
      expect(connectBaseFor('http://10.0.0.5:4533/').toString(), 'http://10.0.0.5:$connectPort');
    });

    test('through Tailscale, beside Navidrome as before', () {
      expect(connectBaseFor('https://music.tail1234.ts.net').toString(), 'https://music.tail1234.ts.net/sonar-connect');
      expect(connectBaseFor('http://127.0.0.1:4533').toString(), 'http://127.0.0.1:$connectPort');
      // A plain-http name is never treated as the home network.
      expect(connectBaseFor('http://music.example.com').toString(), 'http://music.example.com/sonar-connect');
    });
  });

  group('the TV on Connect', () {
    tearDown(() => debugTvOverride = null);

    Future<ConnectDeviceInfo> me() async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final c = ProviderContainer(overrides: [dbProvider.overrideWithValue(db)]);
      addTearDown(c.dispose);
      return c.read(connectDeviceProvider.future);
    }

    test('calls itself a TV', () async {
      debugTvOverride = true;
      final d = await me();
      expect((d.name, d.kind), ('TV', 'tv'));
    });

    test('a PC still calls itself a PC (tests run as a desktop)', () async {
      debugTvOverride = false;
      final d = await me();
      expect(d.kind, isNot('tv'));
    });

    test('and other devices name it "your TV"', () {
      final tv = ConnectDevice(id: 'x', name: 'TV', kind: 'tv', state: const {}, positionAt: DateTime(2026));
      expect(deviceLabel(tv), 'your TV');
    });
  });
}
