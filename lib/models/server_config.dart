import 'meal_models.dart';

/// 服务器下发配置（GET /api/v1/config）。字段缺失时用安全默认值：
/// 功能开关默认开（拉不到配置不误关入口），公告为空不展示。
class ServerConfig {
  const ServerConfig({
    this.announcement = '',
    this.minVersion = '',
    this.diabetesFeature = true,
    this.glucoseFeature = true,
    this.defaultModel = '',
    this.dailyQuota,
  });

  final String announcement;
  final String minVersion;
  final bool diabetesFeature;
  final bool glucoseFeature;
  final String defaultModel;

  /// 服务器下发的每日识别配额（免费版）；null 表示未下发，用本地兜底。
  final int? dailyQuota;

  bool get hasAnnouncement => announcement.trim().isNotEmpty;

  /// 当前版本低于 min_version 时需要提示升级。
  bool needsUpgrade(String currentVersion) {
    if (minVersion.trim().isEmpty) return false;
    return compareVersions(currentVersion, minVersion) < 0;
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'announcement': announcement,
      'min_version': minVersion,
      'features': <String, dynamic>{
        'diabetes': diabetesFeature,
        'glucose': glucoseFeature,
      },
      'default_model': defaultModel,
      'daily_quota': dailyQuota,
    };
  }

  factory ServerConfig.fromJson(Map<String, dynamic> json) {
    final dynamic featuresRaw = json['features'];
    final Map<String, dynamic> features = featuresRaw is Map
        ? Map<String, dynamic>.from(featuresRaw)
        : const <String, dynamic>{};
    final int? quota = json['daily_quota'] == null
        ? null
        : jsonToInt(json['daily_quota'], fallback: -1);
    return ServerConfig(
      announcement: jsonToString(json['announcement']),
      minVersion: jsonToString(json['min_version'] ?? json['minVersion']),
      diabetesFeature: jsonToBool(features['diabetes'], fallback: true),
      glucoseFeature: jsonToBool(features['glucose'], fallback: true),
      defaultModel: jsonToString(json['default_model'] ?? json['defaultModel']),
      dailyQuota: (quota == null || quota < 0) ? null : quota,
    );
  }
}

/// 语义版本比较：a<b 返回 -1，相等 0，a>b 返回 1。忽略 +build 与 -后缀。
int compareVersions(String a, String b) {
  List<int> parse(String value) {
    final String core = value.trim().split('+').first.split('-').first;
    return core
        .split('.')
        .map(
            (part) => int.tryParse(part.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0)
        .toList();
  }

  final List<int> left = parse(a);
  final List<int> right = parse(b);
  final int length = left.length > right.length ? left.length : right.length;
  for (int i = 0; i < length; i++) {
    final int l = i < left.length ? left[i] : 0;
    final int r = i < right.length ? right[i] : 0;
    if (l != r) return l < r ? -1 : 1;
  }
  return 0;
}
