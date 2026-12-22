import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../core/constants/app_constants.dart';
import '../models/app_settings.dart';
import '../models/billing_models.dart';
import '../models/diabetes_models.dart';
import '../models/meal_models.dart';
import '../models/server_config.dart';
import 'server_vision_service.dart';
import 'vision_nutrition_service.dart' show VisionServiceException;

/// 同步状态（UI 展示）。
enum SyncStatus {
  /// 尚未同步过（或收费未启用前的初始态）。
  idle('未同步'),

  /// 同步进行中。
  syncing('同步中'),

  /// 已与服务器一致。
  synced('已同步'),

  /// 离线/失败，本地有待同步变更，下次自动重试。
  offlinePending('离线待同步'),

  /// 云同步为会员功能，当前未开通。
  memberOnly('会员功能');

  const SyncStatus(this.label);

  final String label;
}

/// 解析服务器时间：兼容 unix 毫秒 / 秒 / ISO 字符串，失败返回 null。
int? parseServerTimeMs(Object? value) {
  if (value == null) return null;
  if (value is num) {
    final double v = value.toDouble();
    if (v <= 0) return null;
    if (v > 100000000000) return v.round(); // 毫秒
    return (v * 1000).round(); // 秒
  }
  if (value is String) {
    final String trimmed = value.trim();
    final num? numeric = num.tryParse(trimmed);
    if (numeric != null) return parseServerTimeMs(numeric);
    final DateTime? parsed = DateTime.tryParse(trimmed);
    return parsed?.millisecondsSinceEpoch;
  }
  return null;
}

/// 餐食合并：按 id 合并，updated_at 后写胜出；同刻删除墓碑优先。
/// 本地演示记录不参与合并（不上传、不被服务器覆盖），原样保留在结果中。
List<MealEntry> mergeMeals(
  List<MealEntry> local,
  List<MealEntry> remote,
) {
  final Map<String, MealEntry> byId = <String, MealEntry>{};
  for (final MealEntry entry in local) {
    byId[entry.id] = entry;
  }
  for (final MealEntry entry in remote) {
    final MealEntry? existing = byId[entry.id];
    if (existing == null) {
      byId[entry.id] = entry;
      continue;
    }
    if (existing.isDemo) continue;
    final int cmp = entry.updatedAt.compareTo(existing.updatedAt);
    if (cmp > 0 || (cmp == 0 && entry.deleted && !existing.deleted)) {
      // 保留本地图片路径（服务器不存图片）。
      byId[entry.id] = entry.copyWith(
        imagePath: existing.imagePath ?? entry.imagePath,
      );
    }
  }
  final List<MealEntry> merged = byId.values.toList()
    ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  return merged;
}

/// 血糖合并：规则同餐食（后写胜出、墓碑优先）。
List<GlucoseEntry> mergeGlucose(
  List<GlucoseEntry> local,
  List<GlucoseEntry> remote,
) {
  final Map<String, GlucoseEntry> byId = <String, GlucoseEntry>{};
  for (final GlucoseEntry entry in local) {
    byId[entry.id] = entry;
  }
  for (final GlucoseEntry entry in remote) {
    final GlucoseEntry? existing = byId[entry.id];
    if (existing == null) {
      byId[entry.id] = entry;
      continue;
    }
    final int cmp = entry.updatedAt.compareTo(existing.updatedAt);
    if (cmp > 0 || (cmp == 0 && entry.deleted && !existing.deleted)) {
      byId[entry.id] = entry;
    }
  }
  final List<GlucoseEntry> merged = byId.values.toList()
    ..sort((a, b) => b.measuredAt.compareTo(a.measuredAt));
  return merged;
}

/// 档案/设置合并结果。
class SettingsMergeResult {
  const SettingsMergeResult({
    required this.settings,
    required this.profileUpdatedAtMs,
    required this.settingsUpdatedAtMs,
    required this.changed,
  });

  final AppSettings settings;
  final int profileUpdatedAtMs;
  final int settingsUpdatedAtMs;
  final bool changed;
}

/// 档案与设置分别按各自 updated_at（毫秒，嵌在 JSON 内）后写胜出。
/// 服务器 settings 不含密钥，合并时保留本地密钥字段。
SettingsMergeResult mergeProfileSettings({
  required AppSettings local,
  required int localProfileUpdatedAtMs,
  required int localSettingsUpdatedAtMs,
  required Map<String, dynamic>? remoteProfile,
  required Map<String, dynamic>? remoteSettings,
}) {
  AppSettings result = local;
  int profileMs = localProfileUpdatedAtMs;
  int settingsMs = localSettingsUpdatedAtMs;
  bool changed = false;

  if (remoteSettings != null && remoteSettings.isNotEmpty) {
    final int remoteMs = parseServerTimeMs(remoteSettings['updated_at']) ?? 0;
    if (remoteMs > settingsMs) {
      final AppSettings parsed = AppSettings.fromJson(remoteSettings);
      result = parsed.copyWith(
        geminiApiKey: local.geminiApiKey,
        openaiApiKey: local.openaiApiKey,
        supabaseAnonKey: local.supabaseAnonKey,
        profile: result.profile,
      );
      settingsMs = remoteMs;
      changed = true;
    }
  }
  if (remoteProfile != null && remoteProfile.isNotEmpty) {
    final int remoteMs = parseServerTimeMs(remoteProfile['updated_at']) ?? 0;
    if (remoteMs > profileMs) {
      result = result.copyWith(profile: UserProfile.fromJson(remoteProfile));
      profileMs = remoteMs;
      changed = true;
    }
  }
  return SettingsMergeResult(
    settings: result,
    profileUpdatedAtMs: profileMs,
    settingsUpdatedAtMs: settingsMs,
    changed: changed,
  );
}

/// 同步元数据与各类本地缓存（SharedPreferences）。
class SyncLocalStore {
  SyncLocalStore(this._prefs);

  final SharedPreferences _prefs;

  Map<String, dynamic> _readMap(String key) {
    final String? raw = _prefs.getString(key);
    if (raw == null || raw.trim().isEmpty) return <String, dynamic>{};
    try {
      final dynamic decoded = jsonDecode(raw);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {
      // 缓存损坏按空处理，不阻断使用。
    }
    return <String, dynamic>{};
  }

  Future<void> _writeMap(String key, Map<String, dynamic> value) async {
    await _prefs.setString(key, jsonEncode(value));
  }

  // ---- 同步元数据 ----
  Map<String, dynamic> get _meta => _readMap(AppConstants.prefsSyncMetaKey);

  int get lastPullMs => jsonToInt(_meta['last_pull_ms']);
  bool get migrated => jsonToBool(_meta['migrated']);
  bool get dirty => jsonToBool(_meta['dirty']);
  int get profileUpdatedAtMs => jsonToInt(_meta['profile_updated_at_ms']);
  int get settingsUpdatedAtMs => jsonToInt(_meta['settings_updated_at_ms']);
  DateTime? get lastSyncedAt => jsonToDate(_meta['last_synced_at']);

  Future<void> _updateMeta(Map<String, dynamic> patch) async {
    final Map<String, dynamic> meta = _meta..addAll(patch);
    await _writeMap(AppConstants.prefsSyncMetaKey, meta);
  }

  Future<void> markDirty() => _updateMeta(<String, dynamic>{'dirty': true});

  /// 本地档案/设置变更时刷新 updated_at（后写胜出依据）。
  Future<void> touchProfileSettings() async {
    final int now = DateTime.now().millisecondsSinceEpoch;
    await _updateMeta(<String, dynamic>{
      'profile_updated_at_ms': now,
      'settings_updated_at_ms': now,
      'dirty': true,
    });
  }

  Future<void> saveSyncSuccess({
    required int serverTimeMs,
    required int profileUpdatedAtMs,
    required int settingsUpdatedAtMs,
  }) {
    return _updateMeta(<String, dynamic>{
      'last_pull_ms': serverTimeMs,
      'migrated': true,
      'dirty': false,
      'profile_updated_at_ms': profileUpdatedAtMs,
      'settings_updated_at_ms': settingsUpdatedAtMs,
      'last_synced_at': DateTime.now().toIso8601String(),
    });
  }

  /// 清除密钥/换设备账号后重置同步水位：下次全量 pull + 迁移上传。
  Future<void> resetSyncMeta() async {
    await _prefs.remove(AppConstants.prefsSyncMetaKey);
    await _prefs.remove(AppConstants.prefsMembershipCacheKey);
  }

  // ---- 餐食墓碑 ----
  List<MealEntry> readTombstones() {
    final String? raw = _prefs.getString(AppConstants.prefsTombstonesKey);
    if (raw == null || raw.trim().isEmpty) return <MealEntry>[];
    try {
      final dynamic decoded = jsonDecode(raw);
      if (decoded is! List) return <MealEntry>[];
      return decoded
          .whereType<Map<dynamic, dynamic>>()
          .map((item) => MealEntry.fromJson(Map<String, dynamic>.from(item)))
          .where((entry) => entry.deleted)
          .toList();
    } catch (_) {
      return <MealEntry>[];
    }
  }

  Future<void> writeTombstones(List<MealEntry> tombstones) async {
    await _prefs.setString(
      AppConstants.prefsTombstonesKey,
      jsonEncode(
        tombstones.map((entry) => entry.toJson()).toList(growable: false),
      ),
    );
  }

  Future<void> addTombstone(MealEntry entry) async {
    final List<MealEntry> all = readTombstones()
      ..removeWhere((item) => item.id == entry.id)
      ..add(entry.copyWith(deleted: true, updatedAt: DateTime.now()));
    await writeTombstones(all);
    await markDirty();
  }

  // ---- 血糖（含墓碑，界面过滤）----
  List<GlucoseEntry> readGlucoseAll() {
    final String? raw = _prefs.getString(AppConstants.prefsGlucoseKey);
    if (raw == null || raw.trim().isEmpty) return <GlucoseEntry>[];
    try {
      final dynamic decoded = jsonDecode(raw);
      if (decoded is! List) return <GlucoseEntry>[];
      final List<GlucoseEntry> entries = decoded
          .whereType<Map<dynamic, dynamic>>()
          .map((item) => GlucoseEntry.fromJson(Map<String, dynamic>.from(item)))
          .toList()
        ..sort((a, b) => b.measuredAt.compareTo(a.measuredAt));
      return entries;
    } catch (_) {
      return <GlucoseEntry>[];
    }
  }

  Future<void> writeGlucoseAll(List<GlucoseEntry> entries) async {
    final bool ok = await _prefs.setString(
      AppConstants.prefsGlucoseKey,
      jsonEncode(
        entries.map((entry) => entry.toJson()).toList(growable: false),
      ),
    );
    if (!ok) throw StateError('保存血糖记录失败：本地存储写入未成功，请重试。');
  }

  // ---- config 缓存 ----
  ServerConfig? readConfigCache() {
    final Map<String, dynamic> map = _readMap(AppConstants.prefsConfigCacheKey);
    if (map.isEmpty) return null;
    return ServerConfig.fromJson(map);
  }

  Future<void> writeConfigCache(ServerConfig config) {
    return _writeMap(AppConstants.prefsConfigCacheKey, config.toJson());
  }

  // ---- 权益/商品缓存（离线门控依据）----
  MeInfo? readMeCache() {
    final Map<String, dynamic> map =
        _readMap(AppConstants.prefsMembershipCacheKey);
    final dynamic me = map['me'];
    if (me is Map) return MeInfo.fromJson(Map<String, dynamic>.from(me));
    return null;
  }

  ProductsResponse? readProductsCache() {
    final Map<String, dynamic> map =
        _readMap(AppConstants.prefsMembershipCacheKey);
    final dynamic products = map['products'];
    if (products is Map) {
      return ProductsResponse.fromJson(Map<String, dynamic>.from(products));
    }
    return null;
  }

  Future<void> writeMembershipCache({
    MeInfo? me,
    ProductsResponse? products,
  }) async {
    final Map<String, dynamic> map =
        _readMap(AppConstants.prefsMembershipCacheKey);
    if (me != null) map['me'] = me.toJson();
    if (products != null) map['products'] = products.toJson();
    await _writeMap(AppConstants.prefsMembershipCacheKey, map);
  }

  // ---- 公告关闭记录（当日不重复展示同一公告）----
  bool announcementDismissedToday(String announcement) {
    final Map<String, dynamic> map =
        _readMap(AppConstants.prefsAnnouncementDismissedKey);
    final DateTime now = DateTime.now();
    final String today = '${now.year}-${now.month}-${now.day}';
    return map['day'] == today && map['text'] == announcement;
  }

  Future<void> dismissAnnouncement(String announcement) {
    final DateTime now = DateTime.now();
    return _writeMap(
      AppConstants.prefsAnnouncementDismissedKey,
      <String, dynamic>{
        'day': '${now.year}-${now.month}-${now.day}',
        'text': announcement,
      },
    );
  }
}

/// 一次同步的结果（合并后的全量数据，供 Provider 落盘刷新）。
class SyncOutcome {
  const SyncOutcome({
    required this.entries,
    required this.tombstones,
    required this.glucoseAll,
    required this.settings,
    required this.settingsChanged,
  });

  /// 可见餐食（含本地演示记录）。
  final List<MealEntry> entries;
  final List<MealEntry> tombstones;
  final List<GlucoseEntry> glucoseAll;
  final AppSettings settings;
  final bool settingsChanged;
}

/// 服务器同步引擎：pull 合并 → push 全量（幂等 upsert）→ 保存水位。
/// 失败抛错，本地数据不动，dirty 保留待下次重试。
class SyncEngine {
  SyncEngine({required SnapCalServerClient client, required this.store})
      : _client = client;

  final SnapCalServerClient _client;
  final SyncLocalStore store;

  Future<ServerConfig> fetchConfig() async {
    final Map<String, dynamic> json = await _client.getAuthed('/api/v1/config');
    final ServerConfig config = ServerConfig.fromJson(json);
    await store.writeConfigCache(config);
    return config;
  }

  Future<SyncOutcome> sync({
    required List<MealEntry> localEntries,
    required AppSettings localSettings,
    required List<GlucoseEntry> localGlucoseAll,
  }) async {
    // 首次同步（未迁移）全量 pull，与本地既有记录合并后整体上传。
    final int since = store.migrated ? store.lastPullMs : 0;
    final Map<String, dynamic> pulled =
        await _client.getAuthed('/api/v1/sync/pull?since=$since');

    final List<MealEntry> remoteMeals = _parseMeals(pulled['meals']);
    final List<GlucoseEntry> remoteGlucose = _parseGlucose(pulled['glucose']);
    final Map<String, dynamic>? remoteProfile = pulled['profile'] is Map
        ? Map<String, dynamic>.from(pulled['profile'] as Map)
        : null;
    final Map<String, dynamic>? remoteSettings = pulled['settings'] is Map
        ? Map<String, dynamic>.from(pulled['settings'] as Map)
        : null;

    final List<MealEntry> localAll = <MealEntry>[
      ...localEntries,
      ...store.readTombstones(),
    ];
    final List<MealEntry> mergedMeals = mergeMeals(localAll, remoteMeals);
    final List<GlucoseEntry> mergedGlucose =
        mergeGlucose(localGlucoseAll, remoteGlucose);
    final SettingsMergeResult mergedSettings = mergeProfileSettings(
      local: localSettings,
      localProfileUpdatedAtMs: store.profileUpdatedAtMs,
      localSettingsUpdatedAtMs: store.settingsUpdatedAtMs,
      remoteProfile: remoteProfile,
      remoteSettings: remoteSettings,
    );

    // push：演示记录不上传；图片路径为本地路径，不上传。
    final List<Map<String, dynamic>> mealsPayload = mergedMeals
        .where((entry) => !entry.isDemo)
        .map((entry) => entry.toJson()..remove('image_path'))
        .toList();
    final AppSettings settings = mergedSettings.settings;
    final Map<String, dynamic> profilePayload = <String, dynamic>{
      ...settings.profile.toJson(),
      'updated_at': mergedSettings.profileUpdatedAtMs,
    };
    final Map<String, dynamic> settingsPayload = <String, dynamic>{
      ...settings.toJson(),
      'updated_at': mergedSettings.settingsUpdatedAtMs,
    };
    final Map<String, dynamic> pushResult =
        await _client.postAuthed('/api/v1/sync/push', <String, dynamic>{
      'meals': mealsPayload,
      'profile': profilePayload,
      'settings': settingsPayload,
      'glucose':
          mergedGlucose.map((entry) => entry.toJson()).toList(growable: false),
    });

    final int serverTimeMs = parseServerTimeMs(pushResult['server_time']) ??
        parseServerTimeMs(pulled['server_time']) ??
        DateTime.now().millisecondsSinceEpoch;
    await store.saveSyncSuccess(
      serverTimeMs: serverTimeMs,
      profileUpdatedAtMs: mergedSettings.profileUpdatedAtMs,
      settingsUpdatedAtMs: mergedSettings.settingsUpdatedAtMs,
    );

    return SyncOutcome(
      entries:
          mergedMeals.where((entry) => !entry.deleted).toList(growable: false),
      tombstones:
          mergedMeals.where((entry) => entry.deleted).toList(growable: false),
      glucoseAll: mergedGlucose,
      settings: settings,
      settingsChanged: mergedSettings.changed,
    );
  }

  List<MealEntry> _parseMeals(Object? raw) {
    if (raw is! List) return <MealEntry>[];
    final List<MealEntry> meals = <MealEntry>[];
    for (final dynamic item in raw) {
      if (item is Map) {
        try {
          meals.add(MealEntry.fromJson(Map<String, dynamic>.from(item)));
        } catch (_) {
          // 跳过损坏的单条，避免整轮同步失败。
        }
      }
    }
    return meals;
  }

  List<GlucoseEntry> _parseGlucose(Object? raw) {
    if (raw is! List) return <GlucoseEntry>[];
    final List<GlucoseEntry> entries = <GlucoseEntry>[];
    for (final dynamic item in raw) {
      if (item is Map) {
        try {
          entries.add(GlucoseEntry.fromJson(Map<String, dynamic>.from(item)));
        } catch (_) {
          // 同上。
        }
      }
    }
    return entries;
  }
}

/// 收费接口（商品 / 权益 / 下单）。
class BillingService {
  BillingService({required SnapCalServerClient client, required this.store})
      : _client = client;

  final SnapCalServerClient _client;
  final SyncLocalStore store;

  Future<ProductsResponse> fetchProducts() async {
    final Map<String, dynamic> json =
        await _client.getAuthed('/api/v1/products');
    final ProductsResponse products = ProductsResponse.fromJson(json);
    await store.writeMembershipCache(products: products);
    return products;
  }

  Future<MeInfo> fetchMe() async {
    final Map<String, dynamic> json = await _client.getAuthed('/api/v1/me');
    final MeInfo me = MeInfo.fromJson(json);
    await store.writeMembershipCache(me: me);
    return me;
  }

  /// 下单，返回 (orderId, payUrl)。
  Future<({String orderId, String payUrl})> createOrder(
    String productId,
  ) async {
    final Map<String, dynamic> json = await _client.postAuthed(
      '/api/v1/orders',
      <String, dynamic>{'product_id': productId},
    );
    final String orderId = jsonToString(json['order_id'] ?? json['orderId']);
    final String payUrl = jsonToString(json['pay_url'] ?? json['payUrl']);
    if (payUrl.isEmpty) {
      throw VisionServiceException('下单失败：服务器未返回支付链接，请稍后重试。');
    }
    return (orderId: orderId, payUrl: payUrl);
  }
}
