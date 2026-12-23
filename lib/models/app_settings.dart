import 'meal_models.dart';

/// 识别引擎类型。
///
/// 产品开发规则①：大模型 token 统一走 ad3011 管理后台网关，客户端不再
/// 直连模型厂商、不再让用户自填模型 API Key。真实识别只有「拍卡记服务器」
/// 一条路（服务器转发到 ad3011 网关）；演示模式为本地示例数据，不调模型。
/// 旧版本的 gemini/openai/supabase 引擎设置读取时一律迁移为服务器引擎。
enum RecognitionEngine {
  server('拍卡记服务器', '默认引擎：照片发送到 snapcal.workbao.net 识别，免配置，有每日免费次数'),
  demo('演示模式', '内置模拟数据，无需配置，可直接体验完整流程');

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
    }
  }

  static RecognitionEngine fromStorage(Object? value) {
    if (value == null) return RecognitionEngine.server;
    final raw = value.toString().trim();
    if (raw.toLowerCase() == 'demo' || raw == '演示模式') {
      return RecognitionEngine.demo;
    }
    // server 及旧版 gemini/openai/supabase 等一律归到服务器引擎。
    return RecognitionEngine.server;
  }
}

/// 应用设置（识别引擎、个人目标、身体信息）。不再包含任何模型 API Key。
class AppSettings {
  const AppSettings({
    this.engine = RecognitionEngine.server,
    this.profile = const UserProfile(),
    this.dailyTarget = DailyTarget.defaults,
    this.targetIsManual = false,
    this.aiConsentGiven = false,
    this.carbBudgetGrams,
  });

  final RecognitionEngine engine;
  final UserProfile profile;
  final DailyTarget dailyTarget;
  final bool targetIsManual;

  /// 是否已同意把照片发送给 AI 识别（非演示引擎首次识别前确认）。
  final bool aiConsentGiven;

  /// 每日碳水预算（克，糖尿病管理）；null 表示按总热量目标 45% 自动折算。
  final double? carbBudgetGrams;

  AppSettings copyWith({
    RecognitionEngine? engine,
    UserProfile? profile,
    DailyTarget? dailyTarget,
    bool? targetIsManual,
    bool? aiConsentGiven,
    double? carbBudgetGrams,
    bool clearCarbBudget = false,
  }) {
    return AppSettings(
      engine: engine ?? this.engine,
      profile: profile ?? this.profile,
      dailyTarget: dailyTarget ?? this.dailyTarget,
      targetIsManual: targetIsManual ?? this.targetIsManual,
      aiConsentGiven: aiConsentGiven ?? this.aiConsentGiven,
      carbBudgetGrams:
          clearCarbBudget ? null : (carbBudgetGrams ?? this.carbBudgetGrams),
    );
  }

  /// 设置 JSON 不包含任何密钥（客户端已无模型 Key；服务器令牌只存安全存储）。
  Map<String, dynamic> toJson({bool includeSecrets = false}) {
    return <String, dynamic>{
      'engine': engine.name,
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
    return AppSettings(
      engine: RecognitionEngine.fromStorage(json['engine']),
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
