import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../core/constants/app_constants.dart';
import '../models/app_settings.dart';
import '../models/diabetes_models.dart';
import '../models/meal_models.dart';
import 'secure_store.dart';

/// 本地数据仓库接口：离线优先，记录与设置存 SharedPreferences JSON，
/// 服务器令牌只存安全存储（Keychain/Keystore），不进设置 JSON。
/// 客户端已无模型 API Key（识别统一走服务器→ad3011 网关）。
abstract class MealRepository {
  /// 同步读取全部记录（按时间倒序）。
  List<MealEntry> readEntries();

  /// 覆盖写入全部记录；落盘失败抛错。
  Future<void> writeEntries(List<MealEntry> entries);

  /// 同步读取应用设置。
  AppSettings readSettings();

  /// 覆盖写入应用设置；落盘失败抛错。
  Future<void> writeSettings(AppSettings settings);

  /// 清除全部密钥（服务器令牌及旧版遗留模型 Key）。
  Future<void> clearSecrets();

  /// 清空本地记录与设置（含密钥）。
  Future<void> clearAll();
}

/// 旧版明文密钥字段（自带 Key 入口已下线，启动时从设置 JSON 中清除）。
const List<String> _legacySecretFields = <String>[
  'gemini_api_key',
  'openai_api_key',
  'supabase_anon_key',
  'supabase_url',
  'gemini_model',
  'openai_model',
];

/// 启动时预载安全存储中的服务器令牌，并清理旧版遗留的模型 API Key：
/// 设置 JSON 里的明文字段删除、安全存储里的旧 Key 删除，不再保留。
/// 任何失败都不阻断启动。
Future<Map<String, String>> loadSecretsAndMigrate({
  required SharedPreferences prefs,
  required SecureStore store,
}) async {
  final result = <String, String>{};
  try {
    for (final key in SecureKeys.all) {
      final value = await store.read(key);
      if (value != null && value.isNotEmpty) result[key] = value;
    }
    for (final key in SecureKeys.legacyModelKeys) {
      await store.delete(key);
    }
  } catch (_) {
    // 安全存储不可用时继续，不崩溃。
  }
  try {
    final raw = prefs.getString(AppConstants.prefsSettingsKey);
    if (raw != null && raw.trim().isNotEmpty) {
      final dynamic decoded = jsonDecode(raw);
      if (decoded is Map) {
        final map = Map<String, dynamic>.from(decoded);
        var changed = false;
        for (final field in _legacySecretFields) {
          if (map.remove(field) != null) changed = true;
        }
        if (changed) {
          await prefs.setString(
            AppConstants.prefsSettingsKey,
            jsonEncode(map),
          );
        }
      }
    }
  } catch (_) {
    // 设置损坏等情况留待 readSettings 处理（含备份）。
  }
  return result;
}

/// 基于 SharedPreferences 的本地 JSON 持久化实现。
class LocalJsonMealRepository implements MealRepository {
  LocalJsonMealRepository(
    this._prefs, {
    SecureStore? secureStore,
    Map<String, String> preloadedSecrets = const <String, String>{},
  })  : _secureStore = secureStore ?? FlutterSecureStore(),
        _secrets = Map<String, String>.from(preloadedSecrets);

  final SharedPreferences _prefs;
  final SecureStore _secureStore;
  final Map<String, String> _secrets;

  /// 损坏 blob 备份：写到带时间戳的 key，避免下次保存覆盖后无从恢复。
  void _backupCorrupt(String baseKey, String raw) {
    try {
      final prefix = '$baseKey.corrupt.';
      for (final key in _prefs.getKeys()) {
        if (key.startsWith(prefix) && _prefs.getString(key) == raw) return;
      }
      final stamp = DateTime.now().millisecondsSinceEpoch;
      // 同步读路径里无法 await，备份写入为尽力而为。
      _prefs.setString('$prefix$stamp', raw);
    } catch (_) {
      // 备份失败不阻断读取。
    }
  }

  @override
  List<MealEntry> readEntries() {
    final raw = _prefs.getString(AppConstants.prefsEntriesKey);
    if (raw == null || raw.trim().isEmpty) return <MealEntry>[];
    try {
      final dynamic decoded = jsonDecode(raw);
      if (decoded is! List) {
        _backupCorrupt(AppConstants.prefsEntriesKey, raw);
        return <MealEntry>[];
      }
      final entries = <MealEntry>[];
      for (final dynamic item in decoded) {
        if (item is Map) {
          try {
            entries.add(MealEntry.fromJson(Map<String, dynamic>.from(item)));
          } catch (_) {
            // 跳过损坏的单条记录，避免全部数据不可用。
          }
        }
      }
      entries.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      return entries;
    } catch (_) {
      _backupCorrupt(AppConstants.prefsEntriesKey, raw);
      return <MealEntry>[];
    }
  }

  @override
  Future<void> writeEntries(List<MealEntry> entries) async {
    final encoded = jsonEncode(
      entries.map((entry) => entry.toJson()).toList(growable: false),
    );
    final ok = await _prefs.setString(AppConstants.prefsEntriesKey, encoded);
    if (!ok) {
      throw StateError('保存记录失败：本地存储写入未成功，请重试。');
    }
  }

  @override
  AppSettings readSettings() {
    AppSettings base = const AppSettings();
    final raw = _prefs.getString(AppConstants.prefsSettingsKey);
    if (raw != null && raw.trim().isNotEmpty) {
      try {
        final dynamic decoded = jsonDecode(raw);
        if (decoded is Map) {
          base = AppSettings.fromJson(Map<String, dynamic>.from(decoded));
        } else {
          _backupCorrupt(AppConstants.prefsSettingsKey, raw);
        }
      } catch (_) {
        _backupCorrupt(AppConstants.prefsSettingsKey, raw);
      }
    }
    return base;
  }

  @override
  Future<void> writeSettings(AppSettings settings) async {
    final ok = await _prefs.setString(
      AppConstants.prefsSettingsKey,
      jsonEncode(settings.toJson()),
    );
    if (!ok) {
      throw StateError('保存设置失败：本地存储写入未成功，请重试。');
    }
  }

  @override
  Future<void> clearSecrets() async {
    _secrets.clear();
    for (final key in <String>[
      ...SecureKeys.all,
      ...SecureKeys.legacyModelKeys
    ]) {
      await _secureStore.delete(key);
    }
  }

  @override
  Future<void> clearAll() async {
    await _prefs.remove(AppConstants.prefsEntriesKey);
    await _prefs.remove(AppConstants.prefsSettingsKey);
    await clearSecrets();
    if (_prefs.containsKey(AppConstants.prefsEntriesKey) ||
        _prefs.containsKey(AppConstants.prefsSettingsKey)) {
      throw StateError('清空本地数据失败：本地存储操作未成功，请重试。');
    }
  }
}

/// 生成用于「导出本地数据」的 JSON 对象（不包含任何令牌）。
Map<String, dynamic> buildExportPayload({
  required List<MealEntry> entries,
  required AppSettings settings,
  List<GlucoseEntry> glucose = const <GlucoseEntry>[],
}) {
  final sorted = [...entries]
    ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  return <String, dynamic>{
    'app': AppConstants.appFullName,
    'version': AppConstants.appVersion,
    'build': AppConstants.appBuildNumber,
    'exported_at': DateTime.now().toIso8601String(),
    'note': '本导出文件不包含任何令牌。',
    'settings': settings.toJson(includeSecrets: false),
    'entries': sorted.map((entry) => entry.toJson()).toList(growable: false),
    'glucose': glucose
        .where((entry) => !entry.deleted)
        .map((entry) => entry.toJson())
        .toList(growable: false),
  };
}

/// 生成格式化的导出 JSON 字符串。
String buildExportJson({
  required List<MealEntry> entries,
  required AppSettings settings,
  List<GlucoseEntry> glucose = const <GlucoseEntry>[],
}) {
  return const JsonEncoder.withIndent('  ').convert(
    buildExportPayload(entries: entries, settings: settings, glucose: glucose),
  );
}
