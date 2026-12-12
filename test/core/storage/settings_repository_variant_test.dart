import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:skystream/core/storage/settings_repository.dart';
import 'package:skystream/core/storage/storage_service.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late StorageService storage;
  late SettingsRepository repo;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('settings_repo_variant_test');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async => dir.path,
    );
    storage = StorageService();
    await storage.init();
    repo = SettingsRepository(storage);
  });

  tearDown(() async {
    await Hive.close();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    if (dir.existsSync()) {
      dir.deleteSync(recursive: true);
    }
  });

  group('SettingsRepository variant & quality persistence', () {
    test('getTitleVariant / setTitleVariant round-trips and clears cleanly', () async {
      expect(repo.getTitleVariant('com.hdrezka', '123'), isNull);

      await repo.setTitleVariant('com.hdrezka', '123', '56');
      expect(repo.getTitleVariant('com.hdrezka', '123'), '56');

      await repo.setTitleVariant('com.hdrezka', '123', '');
      expect(repo.getTitleVariant('com.hdrezka', '123'), isNull);

      await repo.setTitleVariant('com.hdrezka', '123', '110');
      await repo.setTitleVariant('com.hdrezka', '123', null);
      expect(repo.getTitleVariant('com.hdrezka', '123'), isNull);

      // Empty packageName or titleId are ignored safely.
      await repo.setTitleVariant('', '123', '56');
      await repo.setTitleVariant('com.hdrezka', '', '56');
      expect(repo.getTitleVariant('', '123'), isNull);
      expect(repo.getTitleVariant('com.hdrezka', ''), isNull);
    });

    test(
      'getVariantQuality / setVariantQuality round-trips per variant and clears cleanly',
      () async {
        expect(repo.getVariantQuality('com.hdrezka', '123', '56'), isNull);

        await repo.setVariantQuality('com.hdrezka', '123', '56', '1080p Ultra');
        await repo.setVariantQuality('com.hdrezka', '123', '110', '720p');

        expect(
          repo.getVariantQuality('com.hdrezka', '123', '56'),
          '1080p Ultra',
        );
        expect(repo.getVariantQuality('com.hdrezka', '123', '110'), '720p');

        await repo.setVariantQuality('com.hdrezka', '123', '56', null);
        expect(repo.getVariantQuality('com.hdrezka', '123', '56'), isNull);
        expect(repo.getVariantQuality('com.hdrezka', '123', '110'), '720p');
      },
    );

    test(
      'getGlobalPreferredQualityKey / setGlobalPreferredQualityKey round-trips and clears cleanly',
      () async {
        expect(repo.getGlobalPreferredQualityKey('com.hdrezka'), isNull);

        await repo.setGlobalPreferredQualityKey('com.hdrezka', '1080p');
        expect(repo.getGlobalPreferredQualityKey('com.hdrezka'), '1080p');

        await repo.setGlobalPreferredQualityKey('com.hdrezka', '');
        expect(repo.getGlobalPreferredQualityKey('com.hdrezka'), isNull);
      },
    );

    test(
      'long keys (>240 chars) exercise MD5 hash fallback without Hive errors or collisions',
      () async {
        final longPkg = 'com.example.${'a' * 150}';
        final longTitleA = 'title_${'b' * 150}_1';
        final longTitleB = 'title_${'b' * 150}_2';
        final longVariantA = 'variant_${'c' * 100}_A';
        final longVariantB = 'variant_${'c' * 100}_B';

        await repo.setTitleVariant(longPkg, longTitleA, 'voice-1');
        await repo.setTitleVariant(longPkg, longTitleB, 'voice-2');

        expect(repo.getTitleVariant(longPkg, longTitleA), 'voice-1');
        expect(repo.getTitleVariant(longPkg, longTitleB), 'voice-2');

        await repo.setVariantQuality(longPkg, longTitleA, longVariantA, '1080p');
        await repo.setVariantQuality(longPkg, longTitleA, longVariantB, '720p');

        expect(
          repo.getVariantQuality(longPkg, longTitleA, longVariantA),
          '1080p',
        );
        expect(
          repo.getVariantQuality(longPkg, longTitleA, longVariantB),
          '720p',
        );

        final longPkg2 = 'com.example.${'a' * 250}_2';
        await repo.setGlobalPreferredQualityKey(longPkg, '2160p');
        await repo.setGlobalPreferredQualityKey(longPkg2, '480p');

        expect(repo.getGlobalPreferredQualityKey(longPkg), '2160p');
        expect(repo.getGlobalPreferredQualityKey(longPkg2), '480p');
      },
    );
  });
}
