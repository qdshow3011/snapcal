import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../core/constants/app_constants.dart';
import '../models/meal_models.dart';
import 'secure_store.dart';
import 'vision_nutrition_service.dart';

/// 服务器错误码 → 中文提示。unauthorized 由客户端自动重注册重试，不直接展示。
const Map<String, String> serverErrorMessages = <String, String>{
  'disabled': '账号已被停用，如有疑问请通过意见反馈联系我们。',
  'quota_exceeded': '今日识别次数已用完。开通会员可大幅提高配额，也可明天再来或到设置里切换其它识别引擎。',
  'rate_limited': '操作太频繁，请稍后再试。',
  'maintenance': '服务维护中，请稍后再试。',
  'version_too_old': '当前版本太旧，请更新 App 后再试。',
  'upstream_error': '识别服务暂时不可用，请稍后重试。',
};

String _platformName() {
  switch (defaultTargetPlatform) {
    case TargetPlatform.iOS:
      return 'ios';
    case TargetPlatform.android:
      return 'android';
    case TargetPlatform.macOS:
      return 'macos';
    case TargetPlatform.windows:
      return 'windows';
    case TargetPlatform.linux:
      return 'linux';
    case TargetPlatform.fuchsia:
      return 'fuchsia';
  }
}

/// 拍卡记服务器客户端：设备匿名账号（uid + 令牌存安全存储）+ Bearer 调用。
class SnapCalServerClient {
  SnapCalServerClient({
    http.Client? client,
    SecureStore? secureStore,
    this.baseUrl = AppConstants.serverBaseUrl,
    String? platform,
  })  : _client = client ?? http.Client(),
        _secureStore = secureStore ?? FlutterSecureStore(),
        _platform = platform ?? _platformName();

  final http.Client _client;
  final SecureStore _secureStore;
  final String baseUrl;
  final String _platform;

  String get _base => baseUrl.replaceAll(RegExp(r'/+$'), '');

  Map<String, String> get _jsonHeaders => const <String, String>{
        'Content-Type': 'application/json',
      };

  /// 注册设备匿名账号并保存令牌，返回 token。
  Future<String> register() async {
    final response = await _post(
      '/api/v1/register',
      <String, dynamic>{
        'platform': _platform,
        'app_version':
            '${AppConstants.appVersion}+${AppConstants.appBuildNumber}',
      },
      token: null,
    );
    final data = _decodeMap(response);
    final token = (data['token'] ?? '').toString().trim();
    final userId = (data['user_id'] ?? data['userId'] ?? '').toString().trim();
    if (token.isEmpty) {
      throw VisionServiceException('服务器注册失败：未返回令牌，请稍后重试。');
    }
    await _secureStore.write(SecureKeys.serverToken, token);
    if (userId.isNotEmpty) {
      await _secureStore.write(SecureKeys.serverUserId, userId);
    }
    return token;
  }

  Future<String> _ensureToken() async {
    final existing = await _secureStore.read(SecureKeys.serverToken);
    if (existing != null && existing.trim().isNotEmpty) {
      return existing.trim();
    }
    return register();
  }

  Future<void> _clearToken() async {
    await _secureStore.delete(SecureKeys.serverToken);
    await _secureStore.delete(SecureKeys.serverUserId);
  }

  /// 带鉴权 POST；401/unauthorized 时清令牌、重新注册并重试一次。
  Future<Map<String, dynamic>> postAuthed(
    String path,
    Map<String, dynamic> body,
  ) async {
    var token = await _ensureToken();
    var response = await _post(path, body, token: token);
    if (_isUnauthorized(response)) {
      await _clearToken();
      token = await register();
      response = await _post(path, body, token: token);
      if (_isUnauthorized(response)) {
        await _clearToken();
        throw VisionServiceException(
          '登录状态失效，已自动重新注册仍未成功，请稍后重试。',
          statusCode: response.statusCode,
        );
      }
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _mappedError(response);
    }
    return _decodeMap(response);
  }

  /// 带鉴权 GET；401/unauthorized 时清令牌、重新注册并重试一次。
  Future<Map<String, dynamic>> getAuthed(String path) async {
    var token = await _ensureToken();
    var response = await _get(path, token: token);
    if (_isUnauthorized(response)) {
      await _clearToken();
      token = await register();
      response = await _get(path, token: token);
      if (_isUnauthorized(response)) {
        await _clearToken();
        throw VisionServiceException(
          '登录状态失效，已自动重新注册仍未成功，请稍后重试。',
          statusCode: response.statusCode,
        );
      }
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _mappedError(response);
    }
    return _decodeMap(response);
  }

  Future<http.Response> _get(String path, {required String? token}) async {
    try {
      return await _client.get(
        Uri.parse('$_base$path'),
        headers: <String, String>{
          if (token != null && token.isNotEmpty)
            'Authorization': 'Bearer $token',
        },
      ).timeout(AppConstants.requestTimeout);
    } on TimeoutException {
      throw VisionServiceException('请求超时，请检查网络后重试。');
    } on http.ClientException catch (error) {
      throw VisionServiceException('无法连接拍卡记服务器：${error.message}');
    }
  }

  /// 意见反馈（走服务器 /api/v1/feedback）。
  Future<void> submitFeedback(String content) async {
    await postAuthed('/api/v1/feedback', <String, dynamic>{
      'content': content,
      'platform': _platform,
      'app_version':
          '${AppConstants.appVersion}+${AppConstants.appBuildNumber}',
    });
  }

  Future<http.Response> _post(
    String path,
    Map<String, dynamic> body, {
    required String? token,
  }) async {
    try {
      return await _client
          .post(
            Uri.parse('$_base$path'),
            headers: <String, String>{
              ..._jsonHeaders,
              if (token != null && token.isNotEmpty)
                'Authorization': 'Bearer $token',
            },
            body: jsonEncode(body),
          )
          .timeout(AppConstants.requestTimeout);
    } on TimeoutException {
      throw VisionServiceException('请求超时，请检查网络后重试。');
    } on http.ClientException catch (error) {
      throw VisionServiceException('无法连接拍卡记服务器：${error.message}');
    }
  }

  bool _isUnauthorized(http.Response response) {
    if (response.statusCode == 401) return true;
    return _errorCode(response) == 'unauthorized';
  }

  String? _errorCode(http.Response response) {
    try {
      final dynamic decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map) {
        final dynamic error = decoded['error'];
        if (error is Map && error['code'] != null) {
          return error['code'].toString();
        }
        if (error is String && error.isNotEmpty) return error;
        if (decoded['code'] != null) return decoded['code'].toString();
      }
    } catch (_) {
      // 非 JSON 响应无错误码。
    }
    return null;
  }

  VisionServiceException _mappedError(http.Response response) {
    final code = _errorCode(response);
    final message = code == null ? null : serverErrorMessages[code];
    if (message != null) {
      return VisionServiceException(message, statusCode: response.statusCode);
    }
    if (response.statusCode == 429) {
      return VisionServiceException(
        serverErrorMessages['rate_limited']!,
        statusCode: response.statusCode,
      );
    }
    if (response.statusCode >= 500) {
      return VisionServiceException(
        serverErrorMessages['upstream_error']!,
        statusCode: response.statusCode,
      );
    }
    return VisionServiceException(
      '请求失败（${response.statusCode}），请稍后重试。',
      statusCode: response.statusCode,
    );
  }

  Map<String, dynamic> _decodeMap(http.Response response) {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _mappedError(response);
    }
    try {
      final dynamic decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } on FormatException {
      // 落到下方统一报错。
    }
    throw VisionServiceException('服务器返回了无法解析的响应，请稍后重试。');
  }
}

/// 默认识别引擎：拍卡记服务器。
class ServerVisionService implements VisionNutritionService {
  ServerVisionService({SnapCalServerClient? client})
      : _client = client ?? SnapCalServerClient();

  final SnapCalServerClient _client;

  @override
  String get engineName => 'server';

  @override
  bool get isDemo => false;

  @override
  Future<AnalysisResult> analyze({
    required Uint8List imageBytes,
    required String mimeType,
    required MealType mealType,
    String? note,
  }) async {
    final json = await _client.postAuthed('/api/v1/analyze', <String, dynamic>{
      'image_base64': base64Encode(imageBytes),
      'mime_type': mimeType,
      'meal_type': mealType.name,
      'meal_type_label': mealType.label,
      'note': note ?? '',
    });
    return _parse(json);
  }

  @override
  Future<AnalysisResult> refine({
    required AnalysisResult previous,
    required String instruction,
    Uint8List? imageBytes,
    String? mimeType,
    required MealType mealType,
    String? note,
  }) async {
    final json = await _client.postAuthed('/api/v1/refine', <String, dynamic>{
      'previous': previous.toJson(),
      'instruction': instruction,
      'meal_type': mealType.name,
      'meal_type_label': mealType.label,
      'note': note ?? '',
      'image_base64': (imageBytes != null && imageBytes.isNotEmpty)
          ? base64Encode(imageBytes)
          : '',
      'mime_type': mimeType ?? 'image/jpeg',
    });
    return _parse(json);
  }

  AnalysisResult _parse(Map<String, dynamic> json) {
    var payload = json;
    final dynamic wrapped = json['result'];
    if (wrapped is Map && !json.containsKey('items')) {
      payload = Map<String, dynamic>.from(wrapped);
    }
    try {
      return AnalysisResult.fromJson(payload, engine: engineName);
    } on FormatException catch (error) {
      throw VisionServiceException('识别服务返回的内容无法解析：${error.message}');
    }
  }
}
