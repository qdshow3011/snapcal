import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../core/constants/app_constants.dart';
import '../models/app_settings.dart';
import '../models/meal_models.dart';

/// 本地数据仓库接口：当前离线优先实现使用 SharedPreferences 中的 JSON，
/// 后续可新增 SupabaseMealRepository 实现同一接口，无缝切换。
abstract class MealRepository {
  /// 同步读取全部记录（按时间倒序）。
  List<MealEntry> readEntries();

  /// 覆盖写入全部记录。
  Future<void> writeEntries(List<MealEntry> entries);

  /// 同步读取应用设置。
  AppSettings readSettings();

  /// 覆盖写入应用设置。
  Future<void> writeSettings(AppSettings settings);

  /// 清空本地记录与设置。
  Future<void> clearAll();
}

/// 基于 SharedPreferences 的本地 JSON 持久化实现。
class LocalJsonMealRepository implements MealRepository {
  LocalJsonMealRepository(this._prefs);

  final SharedPreferences _prefs;

  @override
  List<MealEntry> readEntries() {
    final raw = _prefs.getString(AppConstants.prefsEntriesKey);
    if (raw == null || raw.trim().isEmpty) return <MealEntry>[];
    try {
      final dynamic decoded = jsonDecode(raw);
      if (decoded is! List) return <MealEntry>[];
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
      return <MealEntry>[];
    }
  }

  @override
  Future<void> writeEntries(List<MealEntry> entries) async {
    final encoded = jsonEncode(
      entries.map((entry) => entry.toJson()).toList(growable: false),
    );
    await _prefs.setString(AppConstants.prefsEntriesKey, encoded);
  }

  @override
  AppSettings readSettings() {
    final raw = _prefs.getString(AppConstants.prefsSettingsKey);
    if (raw == null || raw.trim().isEmpty) return const AppSettings();
    try {
      final dynamic decoded = jsonDecode(raw);
      if (decoded is Map) {
        return AppSettings.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {
      // 设置损坏时回退默认值。
    }
    return const AppSettings();
  }

  @override
  Future<void> writeSettings(AppSettings settings) async {
    await _prefs.setString(
      AppConstants.prefsSettingsKey,
      jsonEncode(settings.toJson()),
    );
  }

  @override
  Future<void> clearAll() async {
    await _prefs.remove(AppConstants.prefsEntriesKey);
    await _prefs.remove(AppConstants.prefsSettingsKey);
  }
}

/// 生成用于「导出本地数据」的 JSON 对象（不包含任何 API Key）。
Map<String, dynamic> buildExportPayload({
  required List<MealEntry> entries,
  required AppSettings settings,
}) {
  final sorted = [...entries]
    ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  return <String, dynamic>{
    'app': AppConstants.appFullName,
    'version': AppConstants.appVersion,
    'exported_at': DateTime.now().toIso8601String(),
    'note': '本导出文件不包含任何 API Key。',
    'settings': settings.toJson(includeSecrets: false),
    'entries': sorted.map((entry) => entry.toJson()).toList(growable: false),
  };
}

/// 生成格式化的导出 JSON 字符串。
String buildExportJson({
  required List<MealEntry> entries,
  required AppSettings settings,
}) {
  return const JsonEncoder.withIndent('  ').convert(
    buildExportPayload(entries: entries, settings: settings),
  );
}
