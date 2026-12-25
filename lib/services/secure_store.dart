import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../core/constants/app_constants.dart';

/// 安全存储 Key（服务器令牌只存这里，不进 SharedPreferences）。
/// 客户端已无模型 API Key（识别统一走服务器→ad3011 网关）；
/// 旧版本存下的模型 Key 在启动迁移时一并删除（见 meal_repository）。
class SecureKeys {
  SecureKeys._();

  static const String serverToken = 'snapcal.secure.server_token';
  static const String serverUserId = 'snapcal.secure.server_user_id';

  /// 旧版自带 Key 入口遗留的安全存储 Key，启动时清理。
  static const List<String> legacyModelKeys = <String>[
    'snapcal.secure.gemini_api_key',
    'snapcal.secure.openai_api_key',
    'snapcal.secure.supabase_anon_key',
  ];

  static const List<String> all = <String>[
    serverToken,
    serverUserId,
  ];
}

/// 密钥存储抽象，便于测试注入内存实现。
abstract class SecureStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// 内存实现（测试 / 插件不可用时回退）。
class MemorySecureStore implements SecureStore {
  MemorySecureStore([Map<String, String>? initial])
      : _values = <String, String>{...?initial};

  final Map<String, String> _values;

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _values.remove(key);
  }
}

/// App 专属命名空间的安全存储（iOS/macOS Keychain service、Android
/// SharedPreferences 文件名与 key 前缀均为本 App 专属）。
/// Windows/Linux 插件无命名空间选项：靠 key 本身的 snapcal. 前缀隔离，
/// 且 Windows 存储路径由 Company/Product（两 App 已不同）区分。
FlutterSecureStorage namespacedSecureStorage() {
  return const FlutterSecureStorage(
    iOptions: IOSOptions(
      accountName: AppConstants.secureStorageAccountName,
    ),
    mOptions: MacOsOptions(
      accountName: AppConstants.secureStorageAccountName,
    ),
    aOptions: AndroidOptions(
      sharedPreferencesName: AppConstants.secureStorageAndroidPrefsName,
      preferencesKeyPrefix: AppConstants.secureStorageAndroidKeyPrefix,
    ),
  );
}

/// 旧版默认命名空间（迁移来源，迁移后删除本 App 的旧 key）。
FlutterSecureStorage legacySecureStorage() => const FlutterSecureStorage();

/// 当前平台新旧命名空间是否真分离（Windows/Linux/Web 同一底层，
/// 不得做「删旧」迁移，否则会删掉现行令牌）。
bool get secureNamespaceSeparationSupported =>
    !kIsWeb && (Platform.isIOS || Platform.isMacOS || Platform.isAndroid);

/// 把旧默认命名空间里的本 App 令牌迁到新命名空间：
/// 读旧 -> 写新 -> 删旧；新位置已有值时以新为准、仍删旧残留。
/// 只处理本 App 的 key（[keys] 默认 [SecureKeys.all]），不丢登录态。
/// 返回迁移后新命名空间中的全部值。
Future<Map<String, String>> migrateLegacySecureKeys({
  required SecureStore legacy,
  required SecureStore current,
  List<String> keys = SecureKeys.all,
}) async {
  final Map<String, String> result = <String, String>{};
  for (final String key in keys) {
    String? value = await current.read(key);
    final String? legacyValue = await legacy.read(key);
    if ((value == null || value.isEmpty) &&
        legacyValue != null &&
        legacyValue.isNotEmpty) {
      await current.write(key, legacyValue);
      value = legacyValue;
    }
    if (legacyValue != null) {
      await legacy.delete(key);
    }
    if (value != null && value.isNotEmpty) result[key] = value;
  }
  return result;
}

/// 基于 flutter_secure_storage（iOS Keychain / Android Keystore）的实现。
/// 插件不可用（测试环境等）时回退内存，绝不抛错导致崩溃。
class FlutterSecureStore implements SecureStore {
  FlutterSecureStore([FlutterSecureStorage? storage])
      : _storage = storage ?? namespacedSecureStorage();

  /// 旧默认命名空间实例（仅供启动迁移读取/删除旧令牌）。
  FlutterSecureStore.legacyNamespace() : _storage = legacySecureStorage();

  final FlutterSecureStorage _storage;
  final MemorySecureStore _fallback = MemorySecureStore();
  bool _pluginBroken = false;

  @override
  Future<String?> read(String key) async {
    if (_pluginBroken) return _fallback.read(key);
    try {
      return await _storage.read(key: key);
    } catch (_) {
      _pluginBroken = true;
      return _fallback.read(key);
    }
  }

  @override
  Future<void> write(String key, String value) async {
    if (_pluginBroken) return _fallback.write(key, value);
    try {
      await _storage.write(key: key, value: value);
    } catch (_) {
      _pluginBroken = true;
      await _fallback.write(key, value);
    }
  }

  @override
  Future<void> delete(String key) async {
    await _fallback.delete(key);
    if (_pluginBroken) return;
    try {
      await _storage.delete(key: key);
    } catch (_) {
      _pluginBroken = true;
    }
  }
}
