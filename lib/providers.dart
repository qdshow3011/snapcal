import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/constants/app_constants.dart';
import 'core/utils/date_utils.dart';
import 'core/utils/nutrition_calc.dart';
import 'models/app_settings.dart';
import 'models/meal_models.dart';
import 'services/meal_repository.dart';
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

  Future<void> _persist(List<MealEntry> entries) async {
    final sorted = [...entries]
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    // 先落盘成功再更新 state，失败抛错给 UI、界面不假装已保存。
    await ref.read(mealRepositoryProvider).writeEntries(sorted);
    state = AsyncValue.data(sorted);
  }

  Future<void> addEntry(MealEntry entry) {
    return _persist(<MealEntry>[..._current(), entry]);
  }

  Future<void> updateEntry(MealEntry entry) {
    return _persist(
      _current().map((item) => item.id == entry.id ? entry : item).toList(),
    );
  }

  Future<void> deleteEntry(String id) {
    return _persist(
      _current().where((item) => item.id != id).toList(),
    );
  }

  Future<void> clearAll() {
    return _persist(const <MealEntry>[]);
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
