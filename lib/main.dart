import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'providers.dart';
import 'services/meal_repository.dart';
import 'services/secure_store.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final SharedPreferences prefs = await SharedPreferences.getInstance();
  final SecureStore secureStore = FlutterSecureStore();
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
