import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/constants/app_constants.dart';
import 'core/utils/date_utils.dart';
import 'core/utils/nutrition_calc.dart';
import 'models/app_settings.dart';
import 'models/billing_models.dart';
import 'models/diabetes_models.dart';
import 'models/meal_models.dart';
import 'models/server_config.dart';
import 'services/meal_repository.dart';
import 'services/sync_service.dart';
import 'services/secure_store.dart';
import 'services/server_vision_service.dart';
import 'services/vision_nutrition_service.dart';

/// 在 main() 中通过 overrideWithValue 注入已初始化的 SharedPreferences。
final sharedPreferencesProvider = Provider<SharedPreferences>((ref) {
  throw UnimplementedError(
    'sharedPreferencesProvider 必须在 ProviderScope 中 override',
  );
});

/// 安全存储（API Key / 服务器令牌）；测试可 override 为内存实现。
final secureStoreProvider = Provider<SecureStore>((ref) {
  return FlutterSecureStore();
});

/// main() 启动时预载的密钥（安全存储缓存），供 readSettings 同步读取。
final preloadedSecretsProvider = Provider<Map<String, String>>((ref) {
  return const <String, String>{};
});

final mealRepositoryProvider = Provider<MealRepository>((ref) {
  return LocalJsonMealRepository(
    ref.watch(sharedPreferencesProvider),
    secureStore: ref.watch(secureStoreProvider),
    preloadedSecrets: ref.watch(preloadedSecretsProvider),
  );
});

/// 拍卡记服务器客户端（意见反馈等）。
final serverClientProvider = Provider<SnapCalServerClient>((ref) {
  return SnapCalServerClient(secureStore: ref.watch(secureStoreProvider));
});

/// 应用设置（识别引擎、密钥、个人目标）。
class SettingsNotifier extends Notifier<AppSettings> {
  @override
  AppSettings build() {
    return ref.watch(mealRepositoryProvider).readSettings();
  }

  Future<void> _save(AppSettings next) async {
    // 先落盘成功再更新 state，失败时抛错给 UI 且状态不变。
    await ref.read(mealRepositoryProvider).writeSettings(next);
    state = next;
    // 设置变更走同步（会员云同步；离线待同步、下次重试）。
    await ref.read(syncStoreProvider).touchProfileSettings();
    ref.read(syncProvider.notifier).scheduleSync();
  }

  /// 应用服务器合并后的设置（不触发再次同步）。
  Future<void> applyRemote(AppSettings next) async {
    await ref.read(mealRepositoryProvider).writeSettings(next);
    state = next;
  }

  /// 糖尿病模式开关与类型。
  Future<void> saveDiabetesSettings({
    required bool enabled,
    required DiabetesType type,
  }) {
    return _save(
      state.copyWith(
        profile: state.profile.copyWith(
          diabetesEnabled: enabled,
          diabetesType: type,
        ),
      ),
    );
  }

  /// 每日碳水预算手调；grams 为 null 表示恢复自动（热量目标 45% 折算）。
  Future<void> saveCarbBudget(double? grams) {
    return _save(
      grams == null
          ? state.copyWith(clearCarbBudget: true)
          : state.copyWith(carbBudgetGrams: grams),
    );
  }

  Future<void> setEngine(RecognitionEngine engine) {
    return _save(state.copyWith(engine: engine));
  }

  Future<void> updateCredentials({
    String? geminiApiKey,
    String? openaiApiKey,
    String? supabaseUrl,
    String? supabaseAnonKey,
    String? geminiModel,
    String? openAiModel,
  }) {
    return _save(
      state.copyWith(
        geminiApiKey: geminiApiKey,
        openaiApiKey: openaiApiKey,
        supabaseUrl: supabaseUrl,
        supabaseAnonKey: supabaseAnonKey,
        geminiModel: geminiModel,
        openAiModel: openAiModel,
      ),
    );
  }

  /// 一次性保存识别引擎与其配置。
  Future<void> saveEngineSettings({
    required RecognitionEngine engine,
    required String geminiApiKey,
    required String openaiApiKey,
    required String supabaseUrl,
    required String supabaseAnonKey,
    required String geminiModel,
    required String openAiModel,
  }) {
    return _save(
      state.copyWith(
        engine: engine,
        geminiApiKey: geminiApiKey,
        openaiApiKey: openaiApiKey,
        supabaseUrl: supabaseUrl,
        supabaseAnonKey: supabaseAnonKey,
        geminiModel: geminiModel,
        openAiModel: openAiModel,
      ),
    );
  }

  /// 保存身体信息与每日目标；[manual] 为 false 时按 TDEE 自动重算目标。
  Future<void> saveGoalSettings({
    required UserProfile profile,
    bool manual = false,
    DailyTarget? manualTarget,
  }) {
    final target = manual && manualTarget != null && manualTarget.isValid
        ? manualTarget
        : NutritionCalc.recommendedTarget(profile);
    return _save(
      state.copyWith(
        profile: profile,
        dailyTarget: target,
        targetIsManual: manual,
      ),
    );
  }

  Future<void> resetTargetToRecommended() {
    final target = NutritionCalc.recommendedTarget(state.profile);
    return _save(
      state.copyWith(dailyTarget: target, targetIsManual: false),
    );
  }

  /// 记录已同意 AI 数据发送（非演示引擎首次识别前确认后调用）。
  Future<void> setAiConsentGiven() {
    if (state.aiConsentGiven) return Future<void>.value();
    return _save(state.copyWith(aiConsentGiven: true));
  }

  /// 清除密钥并重置设置（引擎配置回到默认，记录与个人目标保留）。
  Future<void> clearSecretsAndReset() async {
    await ref.read(mealRepositoryProvider).clearSecrets();
    // 服务器令牌已清除，下次将注册新设备账号：重置同步水位与权益缓存，
    // 避免按旧账号水位增量拉取漏数据。
    await ref.read(syncStoreProvider).resetSyncMeta();
    await _save(
      state.copyWith(
        engine: RecognitionEngine.server,
        geminiApiKey: '',
        openaiApiKey: '',
        supabaseUrl: '',
        supabaseAnonKey: '',
        geminiModel: AppConstants.defaultGeminiModel,
        openAiModel: AppConstants.defaultOpenAiModel,
        aiConsentGiven: false,
      ),
    );
  }

  Future<void> resetAll() => clearSecretsAndReset();
}

final settingsProvider = NotifierProvider<SettingsNotifier, AppSettings>(
  SettingsNotifier.new,
);

/// 所有用餐记录（按时间倒序）。
class EntriesNotifier extends AsyncNotifier<List<MealEntry>> {
  @override
  Future<List<MealEntry>> build() async {
    return ref.watch(mealRepositoryProvider).readEntries();
  }

  List<MealEntry> _current() => state.asData?.value ?? const <MealEntry>[];

  Future<void> _persist(
    List<MealEntry> entries, {
    bool scheduleSync = true,
  }) async {
    final sorted = [...entries]
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    // 先落盘成功再更新 state，失败抛错给 UI、界面不假装已保存。
    await ref.read(mealRepositoryProvider).writeEntries(sorted);
    state = AsyncValue.data(sorted);
    if (scheduleSync) {
      await ref.read(syncStoreProvider).markDirty();
      ref.read(syncProvider.notifier).scheduleSync();
    }
  }

  /// 同步合并后整体替换（不触发再次同步）。
  Future<void> replaceFromSync(List<MealEntry> entries) {
    return _persist(entries, scheduleSync: false);
  }

  Future<void> addEntry(MealEntry entry) {
    return _persist(<MealEntry>[
      ..._current(),
      entry.copyWith(updatedAt: DateTime.now()),
    ]);
  }

  Future<void> updateEntry(MealEntry entry) {
    final MealEntry stamped = entry.copyWith(updatedAt: DateTime.now());
    return _persist(
      _current().map((item) => item.id == entry.id ? stamped : item).toList(),
    );
  }

  Future<void> deleteEntry(String id) async {
    final List<MealEntry> current = _current();
    for (final MealEntry entry in current) {
      if (entry.id == id && !entry.isDemo) {
        // 删除墓碑：同步时传播删除，防服务器旧数据复活。
        await ref.read(syncStoreProvider).addTombstone(entry);
      }
    }
    await _persist(current.where((item) => item.id != id).toList());
  }

  Future<void> clearAll() async {
    for (final MealEntry entry in _current()) {
      if (!entry.isDemo) {
        await ref.read(syncStoreProvider).addTombstone(entry);
      }
    }
    await _persist(const <MealEntry>[]);
  }
}

final entriesProvider = AsyncNotifierProvider<EntriesNotifier, List<MealEntry>>(
  EntriesNotifier.new,
);

/// 根据当前设置生成识别服务。
final visionServiceProvider = Provider<VisionNutritionService>((ref) {
  final settings = ref.watch(settingsProvider);
  return buildVisionService(
    settings,
    secureStore: ref.watch(secureStoreProvider),
  );
});

/// 首页当前查看的日期（默认今天）。
final selectedDayProvider = StateProvider<DateTime>((ref) {
  return dateOnly(DateTime.now());
});

/// 某一天的全部记录（按时间正序）。
final entriesForDayProvider =
    Provider.family<List<MealEntry>, DateTime>((ref, day) {
  final entries =
      ref.watch(entriesProvider).asData?.value ?? const <MealEntry>[];
  final filtered = entries.where((entry) {
    return isSameDay(entry.createdAt, day);
  }).toList()
    ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
  return filtered;
});

/// 某一天的营养素合计（演示记录不计入，避免污染真实数据）。
final dayTotalsProvider = Provider.family<MacroTotals, DateTime>((ref, day) {
  final entries = ref.watch(entriesForDayProvider(day));
  return MacroTotals.fromItems(
    entries.where((entry) => !entry.isDemo).expand((entry) => entry.items),
  );
});

// ---------------------------------------------------------------------------
// v1.1：服务器同步 / 配置 / 会员权益 / 血糖
// ---------------------------------------------------------------------------

/// 同步本地存储（元数据、墓碑、血糖、缓存）。
final syncStoreProvider = Provider<SyncLocalStore>((ref) {
  return SyncLocalStore(ref.watch(sharedPreferencesProvider));
});

final syncEngineProvider = Provider<SyncEngine>((ref) {
  return SyncEngine(
    client: ref.watch(serverClientProvider),
    store: ref.watch(syncStoreProvider),
  );
});

final billingServiceProvider = Provider<BillingService>((ref) {
  return BillingService(
    client: ref.watch(serverClientProvider),
    store: ref.watch(syncStoreProvider),
  );
});

/// 服务器配置（启动拉取，本地缓存兜底）。
class ServerConfigNotifier extends Notifier<ServerConfig> {
  @override
  ServerConfig build() {
    return ref.watch(syncStoreProvider).readConfigCache() ??
        const ServerConfig();
  }

  void setConfig(ServerConfig config) => state = config;
}

final serverConfigProvider =
    NotifierProvider<ServerConfigNotifier, ServerConfig>(
  ServerConfigNotifier.new,
);

/// 会员权益与商品（离线时用本地缓存判定门控）。
class MembershipState {
  const MembershipState({this.me, this.products});

  final MeInfo? me;
  final ProductsResponse? products;

  bool get isMember => me?.memberActiveAt(DateTime.now()) ?? false;

  /// 收费是否已启用（未拉到时为 null）。
  bool? get billingEnabled => products?.billingEnabled;

  /// 高级功能（糖尿病/周报/云同步）是否可用。
  bool get canUsePremium => MembershipGate.canUsePremium(
        billingEnabled: billingEnabled,
        me: me,
        now: DateTime.now(),
      );

  MembershipState copyWith({MeInfo? me, ProductsResponse? products}) {
    return MembershipState(
      me: me ?? this.me,
      products: products ?? this.products,
    );
  }
}

class MembershipNotifier extends Notifier<MembershipState> {
  @override
  MembershipState build() {
    final SyncLocalStore store = ref.watch(syncStoreProvider);
    return MembershipState(
      me: store.readMeCache(),
      products: store.readProductsCache(),
    );
  }

  void setMe(MeInfo me) => state = state.copyWith(me: me);

  void setProducts(ProductsResponse products) =>
      state = state.copyWith(products: products);

  /// 刷新商品与权益（失败保留缓存，不抛错给 UI）。
  Future<void> refresh() async {
    final BillingService billing = ref.read(billingServiceProvider);
    try {
      setProducts(await billing.fetchProducts());
    } catch (_) {
      // 离线保留缓存。
    }
    try {
      setMe(await billing.fetchMe());
    } catch (_) {
      // 离线保留缓存。
    }
  }
}

final membershipProvider =
    NotifierProvider<MembershipNotifier, MembershipState>(
  MembershipNotifier.new,
);

/// 血糖记录（可见条目，时间倒序；墓碑只存本地存储）。
class GlucoseNotifier extends Notifier<List<GlucoseEntry>> {
  @override
  List<GlucoseEntry> build() {
    return ref
        .watch(syncStoreProvider)
        .readGlucoseAll()
        .where((entry) => !entry.deleted)
        .toList();
  }

  Future<void> _persistAll(List<GlucoseEntry> all) async {
    await ref.read(syncStoreProvider).writeGlucoseAll(all);
    state = all.where((entry) => !entry.deleted).toList()
      ..sort((a, b) => b.measuredAt.compareTo(a.measuredAt));
  }

  Future<void> addEntry(GlucoseEntry entry) async {
    final SyncLocalStore store = ref.read(syncStoreProvider);
    await _persistAll(<GlucoseEntry>[
      ...store.readGlucoseAll(),
      entry.copyWith(updatedAt: DateTime.now()),
    ]);
    await store.markDirty();
    ref.read(syncProvider.notifier).scheduleSync();
  }

  Future<void> deleteEntry(String id) async {
    final SyncLocalStore store = ref.read(syncStoreProvider);
    final List<GlucoseEntry> all = store.readGlucoseAll().map((entry) {
      return entry.id == id
          ? entry.copyWith(deleted: true, updatedAt: DateTime.now())
          : entry;
    }).toList();
    await _persistAll(all);
    await store.markDirty();
    ref.read(syncProvider.notifier).scheduleSync();
  }

  /// 同步合并后刷新（不触发再次同步）。
  Future<void> replaceFromSync(List<GlucoseEntry> all) => _persistAll(all);
}

final glucoseProvider = NotifierProvider<GlucoseNotifier, List<GlucoseEntry>>(
  GlucoseNotifier.new,
);

/// 同步状态展示数据。
class SyncState {
  const SyncState({
    this.status = SyncStatus.idle,
    this.lastSyncedAt,
    this.message = '',
  });

  final SyncStatus status;
  final DateTime? lastSyncedAt;
  final String message;

  SyncState copyWith({
    SyncStatus? status,
    DateTime? lastSyncedAt,
    String? message,
  }) {
    return SyncState(
      status: status ?? this.status,
      lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
      message: message ?? this.message,
    );
  }
}

/// 同步调度：启动拉 config/权益后自动同步；变更后防抖同步；
/// 失败保留本地数据与 dirty 标记，下次变更/启动/手动重试。
class SyncNotifier extends Notifier<SyncState> {
  Timer? _debounce;
  bool _syncing = false;
  bool _bootstrapped = false;

  @override
  SyncState build() {
    ref.onDispose(() => _debounce?.cancel());
    final SyncLocalStore store = ref.watch(syncStoreProvider);
    return SyncState(
      status: store.dirty ? SyncStatus.offlinePending : SyncStatus.idle,
      lastSyncedAt: store.lastSyncedAt,
    );
  }

  bool get _canSync => ref.read(membershipProvider).canUsePremium;

  /// 启动流程：拉 config（公告/版本/开关/配额）→ 拉权益 → 自动同步。
  /// 全部失败不阻断使用（本地缓存离线可看）。
  Future<void> bootstrap() async {
    if (_bootstrapped) return;
    _bootstrapped = true;
    try {
      final ServerConfig config =
          await ref.read(syncEngineProvider).fetchConfig();
      ref.read(serverConfigProvider.notifier).setConfig(config);
      await _applyDefaultModel(config);
    } catch (_) {
      // 离线：用缓存 config。
    }
    await ref.read(membershipProvider.notifier).refresh();
    await syncNow();
  }

  /// config default_model 应用：用户未自定义 Gemini 模型时采用服务器默认。
  Future<void> _applyDefaultModel(ServerConfig config) async {
    final String model = config.defaultModel.trim();
    if (model.isEmpty) return;
    final AppSettings settings = ref.read(settingsProvider);
    if (settings.geminiModel == AppConstants.defaultGeminiModel &&
        model != settings.geminiModel) {
      await ref
          .read(settingsProvider.notifier)
          .applyRemote(settings.copyWith(geminiModel: model));
    }
  }

  /// 变更后防抖同步。
  void scheduleSync() {
    if (!_canSync) {
      state = state.copyWith(status: SyncStatus.memberOnly);
      return;
    }
    state = state.copyWith(status: SyncStatus.offlinePending);
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 1200), () {
      unawaited(syncNow());
    });
  }

  Future<void> syncNow() async {
    if (_syncing) return;
    if (!_canSync) {
      state = state.copyWith(status: SyncStatus.memberOnly);
      return;
    }
    _syncing = true;
    state = state.copyWith(status: SyncStatus.syncing, message: '');
    try {
      final List<MealEntry> entries = ref.read(entriesProvider).asData?.value ??
          ref.read(mealRepositoryProvider).readEntries();
      final SyncOutcome outcome = await ref.read(syncEngineProvider).sync(
            localEntries: entries,
            localSettings: ref.read(settingsProvider),
            localGlucoseAll: ref.read(syncStoreProvider).readGlucoseAll(),
          );
      await ref.read(syncStoreProvider).writeTombstones(outcome.tombstones);
      await ref.read(entriesProvider.notifier).replaceFromSync(outcome.entries);
      await ref
          .read(glucoseProvider.notifier)
          .replaceFromSync(outcome.glucoseAll);
      if (outcome.settingsChanged) {
        await ref.read(settingsProvider.notifier).applyRemote(outcome.settings);
      }
      state = SyncState(
        status: SyncStatus.synced,
        lastSyncedAt: ref.read(syncStoreProvider).lastSyncedAt,
      );
    } catch (error) {
      // 同步失败不丢本地数据，下次自动重试。
      state = state.copyWith(
        status: SyncStatus.offlinePending,
        message: '同步失败，本地数据已保留，将自动重试',
      );
    } finally {
      _syncing = false;
    }
  }
}

final syncProvider = NotifierProvider<SyncNotifier, SyncState>(
  SyncNotifier.new,
);

/// 糖尿病入口是否展示（features 开关）。
final diabetesFeatureProvider = Provider<bool>((ref) {
  return ref.watch(serverConfigProvider).diabetesFeature;
});

final glucoseFeatureProvider = Provider<bool>((ref) {
  return ref.watch(serverConfigProvider).glucoseFeature;
});

/// 糖尿病模式是否生效（开关开 + 功能开 + 会员可用）。
final diabetesActiveProvider = Provider<bool>((ref) {
  final bool enabled = ref.watch(
    settingsProvider.select((settings) => settings.profile.diabetesEnabled),
  );
  return enabled &&
      ref.watch(diabetesFeatureProvider) &&
      ref.watch(membershipProvider).canUsePremium;
});

/// 今日生效碳水预算（克）。
final carbBudgetProvider = Provider<double>((ref) {
  final AppSettings settings = ref.watch(settingsProvider);
  return CarbBudget.effectiveBudgetGrams(
    dailyCalorieTarget: settings.dailyTarget.calories,
    manualGrams: settings.carbBudgetGrams,
  );
});
