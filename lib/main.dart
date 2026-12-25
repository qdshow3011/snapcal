import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'providers.dart';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'core/constants/app_constants.dart';
import 'services/meal_image_store.dart';
import 'services/meal_repository.dart';
import 'services/secure_store.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final SharedPreferences prefs = await SharedPreferences.getInstance();
  final SecureStore secureStore = FlutterSecureStore();
  // 存储隔离迁移：旧默认安全存储命名空间的令牌迁入本 App 专属命名空间，
  // 旧同名图片目录迁入专属目录并改写记录中的图片路径（不丢登录态/图片）。
  if (secureNamespaceSeparationSupported) {
    try {
      await migrateLegacySecureKeys(
        legacy: FlutterSecureStore.legacyNamespace(),
        current: secureStore,
      );
    } catch (_) {
      // 迁移失败不阻断启动，旧令牌仍在，下次启动重试。
    }
  }
  try {
    final Directory documents = await getApplicationDocumentsDirectory();
    await migrateLegacyMealImages(documents);
    final String? rawEntries = prefs.getString(AppConstants.prefsEntriesKey);
    if (rawEntries != null) {
      final String rewritten = rewriteLegacyMealImagePaths(rawEntries);
      if (rewritten != rawEntries) {
        await prefs.setString(AppConstants.prefsEntriesKey, rewritten);
      }
    }
  } catch (_) {
    // 图片迁移失败不阻断启动。
  }
  // 预载安全存储密钥并迁移旧明文密钥，保证 readSettings 同步可用。
  final Map<String, String> secrets = await loadSecretsAndMigrate(
    prefs: prefs,
    store: secureStore,
  );
  runApp(
    ProviderScope(
      overrides: <Override>[
        sharedPreferencesProvider.overrideWithValue(prefs),
        secureStoreProvider.overrideWithValue(secureStore),
        preloadedSecretsProvider.overrideWithValue(secrets),
      ],
      child: const SnapCalApp(),
    ),
  );
}
