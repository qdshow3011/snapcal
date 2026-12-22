/// 全局常量：应用信息、图片压缩参数、默认模型、本地存储 Key、文案。
class AppConstants {
  AppConstants._();

  static const String appName = '拍卡记';
  static const String appNameEn = 'SnapCal';
  static const String appFullName = '拍卡记 SnapCal';
  static const String appTagline = '拍一张，几秒记一餐';
  static const String appVersion = '1.1.0';

  /// 构建号由 CI 通过 --dart-define=APP_BUILD=n 注入。
  static const String appBuildNumber =
      String.fromEnvironment('APP_BUILD', defaultValue: '2');

  /// 自建服务器地址（默认识别引擎、意见反馈）。
  static const String serverBaseUrl = 'https://snapcal.workbao.net';

  /// 上传给视觉模型前，图片最长边压缩到的像素上限。
  static const double maxImageDimension = 1024;

  /// JPEG 压缩质量（0–100）。
  static const int jpegQuality = 70;

  /// 压缩后图片大小上限（字节），超过时提示用户重试。
  static const int maxImageBytes = 5 * 1024 * 1024;

  /// 默认视觉模型（可在设置页修改）。
  static const String defaultGeminiModel = 'gemini-2.5-flash';
  static const String defaultOpenAiModel = 'gpt-4o-mini';

  /// 拍照前/后常见的一键补充说明。
  static const List<String> quickNotes = <String>[
    '少油',
    '米饭减半',
    '只吃一半',
    '外食重油',
    '清淡水煮',
    '多加蔬菜',
    '高蛋白',
  ];

  /// 结果页可一键切换的份量倍率。
  static const List<double> portionScales = <double>[0.5, 1.0, 1.5, 2.0];

  static const String disclaimer = 'AI 营养估算仅供参考，可能存在偏差，不能替代医生或营养师的专业建议；'
      '本应用不提供过敏原或医疗诊断信息。';

  static const String shortDisclaimer = 'AI 估算仅供参考';

  static const String privacySummary = '拍卡记把记录、目标与设置保存在你的设备本地作为缓存；'
      '会员开启云同步后，用餐记录、个人档案、应用设置与血糖记录会同步到拍卡记服务器（snapcal.workbao.net），'
      '以服务器数据为准，离线时可查看本地缓存。API Key 永远只存本机安全存储，不参与同步。'
      '只有在你点击「开始识别」时，压缩后的餐食照片与补充文字才会发送给你选择的识别引擎：\n'
      '• 拍卡记服务器（默认）：发送到 snapcal.workbao.net，由服务器转发给 AI 模型估算；'
      '服务器不保存你的照片与菜品，只记录调用次数等用量信息；\n'
      '• 演示模式：不发送任何图片，使用内置示例数据；\n'
      '• Gemini / OpenAI 直连：直接发送给对应模型服务商，API Key 只保存在本机安全存储；\n'
      '• Supabase 代理：发送到你部署的 Edge Function，由服务端转发给模型。\n'
      '导出的本地数据 JSON 不包含任何 API Key。';

  /// 糖尿病相关页面免责声明（克制文案，不作诊断/用药建议）。
  static const String diabetesDisclaimer = '仅为饮食管理提示，不构成诊断或用药建议；血糖目标与用药请遵医嘱。';

  /// 免费版每日识别次数（服务器 config daily_quota / me 接口为准，此为兜底）。
  static const int freeDailyQuota = 5;

  /// 会员价格本地兜底文案（以服务器 products 为准）。
  static const String memberMonthlyPriceText = '¥18/月';
  static const String memberYearlyPriceText = '¥128/年';

  // ---- 本地存储 Key ----
  static const String prefsEntriesKey = 'snapcal.entries.v1';
  static const String prefsSettingsKey = 'snapcal.settings.v1';
  static const String prefsSeedKey = 'snapcal.seeded.v1';
  static const String prefsGlucoseKey = 'snapcal.glucose.v1';
  static const String prefsTombstonesKey = 'snapcal.tombstones.v1';
  static const String prefsSyncMetaKey = 'snapcal.sync_meta.v1';
  static const String prefsConfigCacheKey = 'snapcal.config_cache.v1';
  static const String prefsMembershipCacheKey = 'snapcal.membership_cache.v1';
  static const String prefsAnnouncementDismissedKey =
      'snapcal.announcement_dismissed.v1';

  // ---- 网络端点 ----
  static const String geminiApiBase =
      'https://generativelanguage.googleapis.com/v1beta/models';
  static const String openAiChatEndpoint =
      'https://api.openai.com/v1/chat/completions';
  static const String supabaseFunctionName = 'analyze-meal';

  // ---- 超时设置 ----
  static const Duration requestTimeout = Duration(seconds: 60);
  static const Duration demoDelay = Duration(milliseconds: 900);
}
