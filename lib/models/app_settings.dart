import '../core/constants/app_constants.dart';
import 'meal_models.dart';

/// 识别引擎类型。
enum RecognitionEngine {
  server('拍卡记服务器', '默认引擎：照片发送到 snapcal.workbao.net 识别，免配置，有每日免费次数'),
  demo('演示模式', '内置模拟数据，无需 API Key，可直接体验完整流程'),
  supabaseProxy('Supabase 代理', '通过 Edge Function 转发模型请求，Key 保存在服务端（上线推荐）'),
  gemini('Gemini 直连', '客户端直接调用 Gemini Flash，API Key 仅保存在本机'),
  openai('OpenAI 直连', '客户端直接调用 OpenAI 视觉模型，API Key 仅保存在本机');

  const RecognitionEngine(this.label, this.description);

  final String label;
  final String description;

  /// 拍照页一行小字：当前引擎与照片去向。
  String get dataDestination {
    switch (this) {
      case RecognitionEngine.server:
        return '当前引擎：拍卡记服务器 · 照片将发送到 snapcal.workbao.net 识别，服务器不保存照片';
      case RecognitionEngine.demo:
        return '当前引擎：演示模式 · 不发送照片，使用内置示例数据';
      case RecognitionEngine.gemini:
        return '当前引擎：Gemini 直连 · 照片将直接发送给 Google Gemini';
      case RecognitionEngine.openai:
        return '当前引擎：OpenAI 直连 · 照片将直接发送给 OpenAI';
      case RecognitionEngine.supabaseProxy:
        return '当前引擎：Supabase 代理 · 照片将发送到你配置的 Supabase 服务';
    }
  }

  static RecognitionEngine fromStorage(Object? value) {
    if (value == null) return RecognitionEngine.server;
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
    if (lower == 'server' || raw == '拍卡记服务器') {
      return RecognitionEngine.server;
    }
    return RecognitionEngine.server;
  }
}

/// 应用设置（识别引擎、密钥、个人目标、身体信息）。
class AppSettings {
  const AppSettings({
    this.engine = RecognitionEngine.server,
    this.geminiApiKey = '',
    this.openaiApiKey = '',
    this.supabaseUrl = '',
    this.supabaseAnonKey = '',
    this.geminiModel = AppConstants.defaultGeminiModel,
    this.openAiModel = AppConstants.defaultOpenAiModel,
    this.profile = const UserProfile(),
    this.dailyTarget = DailyTarget.defaults,
    this.targetIsManual = false,
    this.aiConsentGiven = false,
    this.carbBudgetGrams,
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

  /// 是否已同意把照片发送给 AI 识别（非演示引擎首次识别前确认）。
  final bool aiConsentGiven;

  /// 每日碳水预算（克，糖尿病管理）；null 表示按总热量目标 45% 自动折算。
  final double? carbBudgetGrams;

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
    bool? aiConsentGiven,
    double? carbBudgetGrams,
    bool clearCarbBudget = false,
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
      aiConsentGiven: aiConsentGiven ?? this.aiConsentGiven,
      carbBudgetGrams:
          clearCarbBudget ? null : (carbBudgetGrams ?? this.carbBudgetGrams),
    );
  }

  /// 设置 JSON 永不包含密钥（密钥只存安全存储）；[includeSecrets] 仅为兼容旧调用保留。
  Map<String, dynamic> toJson({bool includeSecrets = false}) {
    return <String, dynamic>{
      'engine': engine.name,
      'supabase_url': supabaseUrl,
      'gemini_model': geminiModel,
      'openai_model': openAiModel,
      'profile': profile.toJson(),
      'daily_target': dailyTarget.toJson(),
      'target_is_manual': targetIsManual,
      'ai_consent_given': aiConsentGiven,
      'carb_budget_grams': carbBudgetGrams,
      'secrets_included': false,
    };
  }

  static double? _parseCarbBudget(Object? value) {
    final parsed = jsonToDoubleOrNull(value);
    if (parsed == null || parsed <= 0 || parsed > 2000) return null;
    return parsed;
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
      aiConsentGiven: jsonToBool(json['ai_consent_given']),
      carbBudgetGrams: _parseCarbBudget(json['carb_budget_grams']),
    );
  }
}
