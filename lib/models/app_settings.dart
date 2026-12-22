import '../core/constants/app_constants.dart';
import 'meal_models.dart';

/// 识别引擎类型。
enum RecognitionEngine {
  demo('演示模式', '内置模拟数据，无需 API Key，可直接体验完整流程'),
  supabaseProxy('Supabase 代理', '通过 Edge Function 转发模型请求，Key 保存在服务端（上线推荐）'),
  gemini('Gemini 直连', '客户端直接调用 Gemini Flash，API Key 仅保存在本机'),
  openai('OpenAI 直连', '客户端直接调用 OpenAI 视觉模型，API Key 仅保存在本机');

  const RecognitionEngine(this.label, this.description);

  final String label;
  final String description;

  static RecognitionEngine fromStorage(Object? value) {
    if (value == null) return RecognitionEngine.demo;
    final raw = value.toString().trim();
    final lower = raw.toLowerCase();
    for (final engine in RecognitionEngine.values) {
      if (engine.name.toLowerCase() == lower ||
          engine.label == raw ||
          engine.name.toLowerCase() == lower.replaceAll('-', '')) {
        return engine;
      }
    }
    if (lower == 'supabase' || lower == 'supabaseproxy') {
      return RecognitionEngine.supabaseProxy;
    }
    return RecognitionEngine.demo;
  }
}

/// 应用设置（识别引擎、密钥、个人目标、身体信息）。
class AppSettings {
  const AppSettings({
    this.engine = RecognitionEngine.demo,
    this.geminiApiKey = '',
    this.openaiApiKey = '',
    this.supabaseUrl = '',
    this.supabaseAnonKey = '',
    this.geminiModel = AppConstants.defaultGeminiModel,
    this.openAiModel = AppConstants.defaultOpenAiModel,
    this.profile = const UserProfile(),
    this.dailyTarget = DailyTarget.defaults,
    this.targetIsManual = false,
  });

  final RecognitionEngine engine;
  final String geminiApiKey;
  final String openaiApiKey;
  final String supabaseUrl;
  final String supabaseAnonKey;
  final String geminiModel;
  final String openAiModel;
  final UserProfile profile;
  final DailyTarget dailyTarget;
  final bool targetIsManual;

  AppSettings copyWith({
    RecognitionEngine? engine,
    String? geminiApiKey,
    String? openaiApiKey,
    String? supabaseUrl,
    String? supabaseAnonKey,
    String? geminiModel,
    String? openAiModel,
    UserProfile? profile,
    DailyTarget? dailyTarget,
    bool? targetIsManual,
  }) {
    return AppSettings(
      engine: engine ?? this.engine,
      geminiApiKey: geminiApiKey ?? this.geminiApiKey,
      openaiApiKey: openaiApiKey ?? this.openaiApiKey,
      supabaseUrl: supabaseUrl ?? this.supabaseUrl,
      supabaseAnonKey: supabaseAnonKey ?? this.supabaseAnonKey,
      geminiModel: geminiModel ?? this.geminiModel,
      openAiModel: openAiModel ?? this.openAiModel,
      profile: profile ?? this.profile,
      dailyTarget: dailyTarget ?? this.dailyTarget,
      targetIsManual: targetIsManual ?? this.targetIsManual,
    );
  }

  /// [includeSecrets] 为 false 时用于导出数据：密钥字段会被清空。
  Map<String, dynamic> toJson({bool includeSecrets = true}) {
    return <String, dynamic>{
      'engine': engine.name,
      'gemini_api_key': includeSecrets ? geminiApiKey : '',
      'openai_api_key': includeSecrets ? openaiApiKey : '',
      'supabase_url': supabaseUrl,
      'supabase_anon_key': includeSecrets ? supabaseAnonKey : '',
      'gemini_model': geminiModel,
      'openai_model': openAiModel,
      'profile': profile.toJson(),
      'daily_target': dailyTarget.toJson(),
      'target_is_manual': targetIsManual,
      'secrets_included': includeSecrets,
    };
  }

  factory AppSettings.fromJson(Map<String, dynamic> json) {
    final profileRaw = json['profile'];
    final targetRaw = json['daily_target'] ?? json['dailyTarget'];
    final target = targetRaw is Map
        ? DailyTarget.fromJson(Map<String, dynamic>.from(targetRaw))
        : DailyTarget.defaults;
    final geminiModel = jsonToString(json['gemini_model'], fallback: '');
    final openAiModel = jsonToString(json['openai_model'], fallback: '');
    return AppSettings(
      engine: RecognitionEngine.fromStorage(json['engine']),
      geminiApiKey: jsonToString(json['gemini_api_key']),
      openaiApiKey: jsonToString(json['openai_api_key']),
      supabaseUrl: jsonToString(json['supabase_url']),
      supabaseAnonKey: jsonToString(json['supabase_anon_key']),
      geminiModel:
          geminiModel.isEmpty ? AppConstants.defaultGeminiModel : geminiModel,
      openAiModel:
          openAiModel.isEmpty ? AppConstants.defaultOpenAiModel : openAiModel,
      profile: profileRaw is Map
          ? UserProfile.fromJson(Map<String, dynamic>.from(profileRaw))
          : const UserProfile(),
      dailyTarget: target,
      targetIsManual: jsonToBool(json['target_is_manual']),
    );
  }
}
