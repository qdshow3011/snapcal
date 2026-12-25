import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:snapcal/core/constants/app_constants.dart';
import 'package:snapcal/services/meal_image_store.dart';
import 'package:snapcal/services/secure_store.dart';

/// 两 App 存储隔离回归：全部 key/命名空间/目录带本 App 前缀，
/// 不含对方品牌字样；旧令牌与旧图片迁移不丢数据。
void main() {
  group('存储隔离命名空间', () {
    test('全部 prefs key 带 snapcal. 前缀', () {
      expect(AppConstants.allPrefsKeys, isNotEmpty);
      for (final String key in AppConstants.allPrefsKeys) {
        expect(key, startsWith('snapcal.'), reason: key);
        expect(key, isNot(contains('tangcal')), reason: key);
      }
    });

    test('全部 secure key 带 snapcal. 前缀', () {
      for (final String key in <String>[
        ...SecureKeys.all,
        ...SecureKeys.legacyModelKeys,
      ]) {
        expect(key, startsWith('snapcal.'), reason: key);
        expect(key, isNot(contains('tangcal')), reason: key);
      }
    });

    test('安全存储命名空间与图片目录为本 App 专属', () {
      expect(AppConstants.storageNamespace, 'snapcal');
      expect(AppConstants.secureStorageAccountName, 'snapcal_secure_storage');
      expect(
        AppConstants.secureStorageAndroidPrefsName,
        'snapcal_secure_storage_prefs',
      );
      expect(AppConstants.mealImagesDirName, 'snapcal_meal_images');
      expect(AppConstants.mealImagesDirName, isNot('meal_images'));
      final storage = namespacedSecureStorage();
      expect(
        storage.iOptions.toMap()['accountName'],
        'snapcal_secure_storage',
      );
      expect(
        storage.mOptions.toMap()['accountName'],
        'snapcal_secure_storage',
      );
      expect(
        storage.aOptions.toMap()['sharedPreferencesName'],
        'snapcal_secure_storage_prefs',
      );
    });

    test('品牌与服务器域名不含对方字样', () {
      expect(AppConstants.appName, isNot(contains('唐卡')));
      expect(AppConstants.appFullName, isNot(contains('唐卡')));
      expect(AppConstants.serverBaseUrl, contains('snapcal.workbao.net'));
      expect(AppConstants.serverBaseUrl, isNot(contains('tangcal')));
    });
  });

  group('旧令牌迁移', () {
    test('读旧写新删旧，不丢登录态', () async {
      final MemorySecureStore legacy = MemorySecureStore(<String, String>{
        SecureKeys.serverToken: 'tok-old',
        SecureKeys.serverUserId: 'uid-old',
      });
      final MemorySecureStore current = MemorySecureStore();
      final Map<String, String> result = await migrateLegacySecureKeys(
        legacy: legacy,
        current: current,
      );
      expect(result[SecureKeys.serverToken], 'tok-old');
      expect(await current.read(SecureKeys.serverToken), 'tok-old');
      expect(await current.read(SecureKeys.serverUserId), 'uid-old');
      expect(await legacy.read(SecureKeys.serverToken), isNull);
      expect(await legacy.read(SecureKeys.serverUserId), isNull);
    });

    test('新位置已有值时以新为准并删旧残留', () async {
      final MemorySecureStore legacy = MemorySecureStore(<String, String>{
        SecureKeys.serverToken: 'tok-stale',
      });
      final MemorySecureStore current = MemorySecureStore(<String, String>{
        SecureKeys.serverToken: 'tok-new',
      });
      final Map<String, String> result = await migrateLegacySecureKeys(
        legacy: legacy,
        current: current,
      );
      expect(result[SecureKeys.serverToken], 'tok-new');
      expect(await legacy.read(SecureKeys.serverToken), isNull);
    });

    test('无旧令牌时不报错', () async {
      final Map<String, String> result = await migrateLegacySecureKeys(
        legacy: MemorySecureStore(),
        current: MemorySecureStore(),
      );
      expect(result, isEmpty);
    });
  });

  group('旧图片目录迁移', () {
    test('图片迁入专属目录、旧目录删除、路径改写', () async {
      final Directory docs =
          await Directory.systemTemp.createTemp('snapcal_isolation_test');
      addTearDown(() => docs.delete(recursive: true));
      final Directory legacyDir = Directory('${docs.path}/meal_images');
      await legacyDir.create(recursive: true);
      await File('${legacyDir.path}/a.jpg').writeAsBytes(<int>[1, 2, 3]);
      await File('${legacyDir.path}/b.jpg').writeAsBytes(<int>[4, 5]);

      final int migrated = await migrateLegacyMealImages(docs);
      expect(migrated, 2);
      expect(
        await File('${docs.path}/snapcal_meal_images/a.jpg').readAsBytes(),
        <int>[1, 2, 3],
      );
      expect(
        await File('${docs.path}/snapcal_meal_images/b.jpg').exists(),
        isTrue,
      );
      expect(await legacyDir.exists(), isFalse);
      expect(
        rewriteLegacyMealImagePaths('${docs.path}/meal_images/a.jpg'),
        '${docs.path}/snapcal_meal_images/a.jpg',
      );
      expect(
        resolveMealImageFile('${docs.path}/meal_images/a.jpg').path,
        '${docs.path}/snapcal_meal_images/a.jpg',
      );
    });

    test('无旧目录时不报错', () async {
      final Directory docs =
          await Directory.systemTemp.createTemp('snapcal_isolation_test');
      addTearDown(() => docs.delete(recursive: true));
      expect(await migrateLegacyMealImages(docs), 0);
    });
  });
}
