import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:snapcal/core/constants/app_constants.dart';
import 'package:snapcal/core/utils/date_utils.dart';
import 'package:snapcal/core/utils/nutrition_calc.dart';
import 'package:snapcal/models/app_settings.dart';
import 'package:snapcal/models/meal_models.dart';
import 'package:snapcal/providers.dart';
import 'package:snapcal/services/meal_repository.dart';
import 'package:snapcal/services/secure_store.dart';
import 'package:snapcal/services/server_vision_service.dart';
import 'package:snapcal/services/vision_nutrition_service.dart';

Map<String, dynamic> _analysisJson() => <String, dynamic>{
      'items': <Map<String, dynamic>>[
        <String, dynamic>{
          'name': '米饭',
          'portion_grams': 150,
          'calories': 174,
          'protein': 3.9,
          'carbs': 38.7,
          'fat': 0.4,
        },
      ],
      'confidence': 0.8,
      'health_tip': '不错',
    };

http.Response _json(Object body, [int status = 200]) {
  return http.Response(
    jsonEncode(body),
    status,
    headers: const <String, String>{'content-type': 'application/json'},
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final Uint8List fakeImage = Uint8List.fromList(List<int>.filled(64, 7));

  group('RecognitionEngine 默认与兼容', () {
    test('默认引擎为拍卡记服务器，旧值兼容读取', () {
      expect(const AppSettings().engine, RecognitionEngine.server);
      expect(RecognitionEngine.server.label, '拍卡记服务器');
      expect(AppConstants.serverBaseUrl, 'https://snapcal.workbao.net');
      expect(
        RecognitionEngine.fromStorage('demo'),
        RecognitionEngine.demo,
      );
      expect(
        RecognitionEngine.fromStorage('gemini'),
        RecognitionEngine.gemini,
      );
      expect(
        RecognitionEngine.fromStorage('openai'),
        RecognitionEngine.openai,
      );
      expect(
        RecognitionEngine.fromStorage('supabase'),
        RecognitionEngine.supabaseProxy,
      );
      expect(
        RecognitionEngine.fromStorage(null),
        RecognitionEngine.server,
      );
    });
  });

  group('ServerVisionService', () {
    test('首次使用自动注册、存令牌并带 Bearer 调用 analyze', () async {
      final List<http.Request> requests = <http.Request>[];
      final MemorySecureStore store = MemorySecureStore();
      final MockClient client = MockClient((http.Request request) async {
        requests.add(request);
        if (request.url.path == '/api/v1/register') {
          final Map<String, dynamic> body =
              jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['platform'], isNotEmpty);
          expect(body['app_version'], contains(AppConstants.appVersion));
          return _json(<String, dynamic>{
            'user_id': 'u1',
            'token': 'tok-1',
          });
        }
        expect(request.url.path, '/api/v1/analyze');
        expect(request.headers['Authorization'], 'Bearer tok-1');
        final Map<String, dynamic> body =
            jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['image_base64'], base64Encode(fakeImage));
        expect(body['mime_type'], 'image/jpeg');
        expect(body['meal_type'], 'lunch');
        expect(body['meal_type_label'], '午餐');
        expect(body['note'], '少油');
        return _json(_analysisJson());
      });
      final ServerVisionService service = ServerVisionService(
        client: SnapCalServerClient(
          client: client,
          secureStore: store,
          platform: 'ios',
        ),
      );
      final AnalysisResult result = await service.analyze(
        imageBytes: fakeImage,
        mimeType: 'image/jpeg',
        mealType: MealType.lunch,
        note: '少油',
      );
      expect(result.engine, 'server');
      expect(result.items.single.name, '米饭');
      expect(await store.read(SecureKeys.serverToken), 'tok-1');
      expect(await store.read(SecureKeys.serverUserId), 'u1');
      expect(requests.length, 2);
    });

    test('401 时清令牌、重新注册并重试一次', () async {
      int registerCount = 0;
      int analyzeCount = 0;
      final MemorySecureStore store = MemorySecureStore(
        <String, String>{SecureKeys.serverToken: 'stale'},
      );
      final MockClient client = MockClient((http.Request request) async {
        if (request.url.path == '/api/v1/register') {
          registerCount++;
          return _json(<String, dynamic>{
            'user_id': 'u2',
            'token': 'fresh',
          });
        }
        analyzeCount++;
        if (request.headers['Authorization'] == 'Bearer stale') {
          return _json(
            <String, dynamic>{
              'error': <String, dynamic>{'code': 'unauthorized'},
            },
            401,
          );
        }
        expect(request.headers['Authorization'], 'Bearer fresh');
        return _json(_analysisJson());
      });
      final ServerVisionService service = ServerVisionService(
        client: SnapCalServerClient(
          client: client,
          secureStore: store,
          platform: 'ios',
        ),
      );
      final AnalysisResult result = await service.analyze(
        imageBytes: fakeImage,
        mimeType: 'image/jpeg',
        mealType: MealType.lunch,
      );
      expect(result.items, isNotEmpty);
      expect(registerCount, 1);
      expect(analyzeCount, 2);
      expect(await store.read(SecureKeys.serverToken), 'fresh');
    });

    test('错误码映射为中文提示', () async {
      const Map<String, String> cases = <String, String>{
        'disabled': '账号已被停用',
        'quota_exceeded': '今日识别次数已用完',
        'rate_limited': '操作太频繁',
        'maintenance': '服务维护中',
        'version_too_old': '请更新 App',
        'upstream_error': '识别服务暂时不可用',
      };
      for (final MapEntry<String, String> entry in cases.entries) {
        final MockClient client = MockClient((http.Request request) async {
          return _json(
            <String, dynamic>{
              'error': <String, dynamic>{'code': entry.key},
            },
            400,
          );
        });
        final ServerVisionService service = ServerVisionService(
          client: SnapCalServerClient(
            client: client,
            secureStore: MemorySecureStore(
              <String, String>{SecureKeys.serverToken: 'tok'},
            ),
            platform: 'ios',
          ),
        );
        await expectLater(
          service.analyze(
            imageBytes: fakeImage,
            mimeType: 'image/jpeg',
            mealType: MealType.lunch,
          ),
          throwsA(
            isA<VisionServiceException>().having(
              (VisionServiceException e) => e.message,
              'message',
              contains(entry.value),
            ),
          ),
          reason: entry.key,
        );
      }
    });

    test('refine 请求体字段齐全', () async {
      final MockClient client = MockClient((http.Request request) async {
        expect(request.url.path, '/api/v1/refine');
        final Map<String, dynamic> body =
            jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['instruction'], '米饭减半');
        expect(body['meal_type'], 'lunch');
        expect(body['meal_type_label'], '午餐');
        expect(body['image_base64'], base64Encode(fakeImage));
        expect(body['mime_type'], 'image/jpeg');
        expect((body['previous'] as Map)['items'], isNotEmpty);
        return _json(_analysisJson());
      });
      final ServerVisionService service = ServerVisionService(
        client: SnapCalServerClient(
          client: client,
          secureStore: MemorySecureStore(
            <String, String>{SecureKeys.serverToken: 'tok'},
          ),
          platform: 'ios',
        ),
      );
      await service.refine(
        previous: AnalysisResult.fromJson(_analysisJson()),
        instruction: '米饭减半',
        imageBytes: fakeImage,
        mimeType: 'image/jpeg',
        mealType: MealType.lunch,
      );
    });
  });

  group('Gemini / Supabase 直连安全', () {
    test('Gemini Key 走请求头、模型名编码、URL 不含 Key', () async {
      late http.Request captured;
      final MockClient client = MockClient((http.Request request) async {
        captured = request;
        return _json(<String, dynamic>{
          'candidates': <Map<String, dynamic>>[
            <String, dynamic>{
              'content': <String, dynamic>{
                'parts': <Map<String, dynamic>>[
                  <String, dynamic>{'text': jsonEncode(_analysisJson())},
                ],
              },
            },
          ],
        });
      });
      final GeminiVisionService service = GeminiVisionService(
        apiKey: 'secret-key',
        model: 'gemini 2.5/flash',
        client: client,
      );
      await service.analyze(
        imageBytes: fakeImage,
        mimeType: 'image/jpeg',
        mealType: MealType.lunch,
      );
      expect(captured.url.toString(), isNot(contains('secret-key')));
      expect(captured.url.toString(), contains('gemini%202.5%2Fflash'));
      expect(captured.headers['x-goog-api-key'], 'secret-key');
    });

    test('Supabase URL 只允许 https', () async {
      final SupabaseProxyVisionService service = SupabaseProxyVisionService(
        baseUrl: 'http://example.supabase.co',
        anonKey: 'anon',
      );
      await expectLater(
        service.analyze(
          imageBytes: fakeImage,
          mimeType: 'image/jpeg',
          mealType: MealType.lunch,
        ),
        throwsA(
          isA<VisionServiceException>().having(
            (VisionServiceException e) => e.message,
            'message',
            contains('https://'),
          ),
        ),
      );
    });

    test('演示 refine「不要X」未匹配时继续执行少油', () async {
      final DemoVisionNutritionService demo = DemoVisionNutritionService();
      final AnalysisResult lunch = await demo.analyze(
        imageBytes: fakeImage,
        mimeType: 'image/jpeg',
        mealType: MealType.lunch,
      );
      final AnalysisResult refined = await demo.refine(
        previous: lunch,
        instruction: '不要辣椒，少油',
        imageBytes: fakeImage,
        mimeType: 'image/jpeg',
        mealType: MealType.lunch,
      );
      expect(refined.totals.fat, lessThan(lunch.totals.fat));
      expect(refined.items.length, lunch.items.length);
    });
  });

  group('MealRepository 数据防丢与密钥', () {
    test('记录 blob 损坏时备份到带时间戳 key 并返回空', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        AppConstants.prefsEntriesKey: '{损坏的 json',
      });
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      final LocalJsonMealRepository repo = LocalJsonMealRepository(
        prefs,
        secureStore: MemorySecureStore(),
      );
      expect(repo.readEntries(), isEmpty);
      final Iterable<String> backupKeys = prefs.getKeys().where(
            (String key) =>
                key.startsWith('${AppConstants.prefsEntriesKey}.corrupt.'),
          );
      expect(backupKeys, isNotEmpty);
      expect(prefs.getString(backupKeys.first), '{损坏的 json');
      // 重复读取不重复备份同一内容。
      repo.readEntries();
      expect(
        prefs
            .getKeys()
            .where(
              (String key) =>
                  key.startsWith('${AppConstants.prefsEntriesKey}.corrupt.'),
            )
            .length,
        1,
      );
    });

    test('旧明文密钥迁移到安全存储并从 prefs 清除', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        AppConstants.prefsSettingsKey: jsonEncode(<String, dynamic>{
          'engine': 'gemini',
          'gemini_api_key': 'legacy-gemini',
          'openai_api_key': 'legacy-openai',
          'supabase_anon_key': 'legacy-anon',
          'supabase_url': 'https://example.supabase.co',
        }),
      });
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      final MemorySecureStore store = MemorySecureStore();
      final Map<String, String> secrets = await loadSecretsAndMigrate(
        prefs: prefs,
        store: store,
      );
      expect(secrets[SecureKeys.geminiApiKey], 'legacy-gemini');
      expect(await store.read(SecureKeys.openaiApiKey), 'legacy-openai');
      final String raw = prefs.getString(AppConstants.prefsSettingsKey)!;
      expect(raw, isNot(contains('legacy-gemini')));
      expect(raw, isNot(contains('gemini_api_key')));

      final LocalJsonMealRepository repo = LocalJsonMealRepository(
        prefs,
        secureStore: store,
        preloadedSecrets: secrets,
      );
      final AppSettings settings = repo.readSettings();
      expect(settings.engine, RecognitionEngine.gemini);
      expect(settings.geminiApiKey, 'legacy-gemini');
      expect(settings.supabaseAnonKey, 'legacy-anon');
    });

    test('writeSettings 密钥只进安全存储、设置 JSON 无密钥', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      final MemorySecureStore store = MemorySecureStore();
      final LocalJsonMealRepository repo = LocalJsonMealRepository(
        prefs,
        secureStore: store,
      );
      await repo.writeSettings(
        const AppSettings(
          engine: RecognitionEngine.gemini,
          geminiApiKey: 'k-gemini',
          openaiApiKey: 'k-openai',
          supabaseAnonKey: 'k-anon',
          aiConsentGiven: true,
        ),
      );
      final String raw = prefs.getString(AppConstants.prefsSettingsKey)!;
      expect(raw, isNot(contains('k-gemini')));
      expect(raw, isNot(contains('api_key')));
      expect(await store.read(SecureKeys.geminiApiKey), 'k-gemini');
      expect(repo.readSettings().geminiApiKey, 'k-gemini');
      expect(repo.readSettings().aiConsentGiven, isTrue);
    });

    test('setString 返回 false 时 writeEntries/writeSettings 抛错', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      SharedPreferencesStorePlatform.instance = _FailingStore();
      try {
        final SharedPreferences prefs = await SharedPreferences.getInstance();
        final LocalJsonMealRepository repo = LocalJsonMealRepository(
          prefs,
          secureStore: MemorySecureStore(),
        );
        await expectLater(
          repo.writeEntries(const <MealEntry>[]),
          throwsA(isA<StateError>()),
        );
        await expectLater(
          repo.writeSettings(const AppSettings()),
          throwsA(isA<StateError>()),
        );
      } finally {
        SharedPreferences.setMockInitialValues(<String, Object>{});
      }
    });
  });

  group('数值上限与宏量一致性', () {
    test('FoodItem.fromJson 钳制上限', () {
      final FoodItem item = FoodItem.fromJson(<String, dynamic>{
        'name': '巨无霸',
        'portion_grams': 99999,
        'calories': 999999,
        'protein': 5000,
        'carbs': 5000,
        'fat': 5000,
      });
      expect(item.portionGrams, 5000);
      expect(item.calories, 10000);
      expect(item.protein, 1000);
      expect(item.carbs, 1000);
      expect(item.fat, 1000);
    });

    test('DailyTarget.isValid 范围与默认折算=2000', () {
      expect(DailyTarget.defaults.carbs, 245);
      final DailyTarget d = DailyTarget.defaults;
      expect(d.protein * 4 + d.carbs * 4 + d.fat * 9, 2000);
      expect(d.isValid, isTrue);
      expect(
        const DailyTarget(calories: 799, protein: 10, carbs: 10, fat: 10)
            .isValid,
        isFalse,
      );
      expect(
        const DailyTarget(calories: 10001, protein: 10, carbs: 10, fat: 10)
            .isValid,
        isFalse,
      );
      expect(
        const DailyTarget(calories: 2000, protein: 1001, carbs: 10, fat: 10)
            .isValid,
        isFalse,
      );
      expect(
        const DailyTarget(calories: 800, protein: 0, carbs: 0, fat: 0).isValid,
        isTrue,
      );
    });

    test('recommendedTarget 极端体型宏量折算≈目标热量', () {
      const List<UserProfile> profiles = <UserProfile>[
        UserProfile(
          gender: Gender.female,
          age: 60,
          heightCm: 150,
          weightKg: 150,
          activityLevel: ActivityLevel.sedentary,
          goal: FitnessGoal.lose,
        ),
        UserProfile(
          gender: Gender.male,
          age: 20,
          heightCm: 190,
          weightKg: 120,
          activityLevel: ActivityLevel.veryActive,
          goal: FitnessGoal.gain,
        ),
        UserProfile(),
      ];
      for (final UserProfile profile in profiles) {
        final DailyTarget target = NutritionCalc.recommendedTarget(profile);
        final double folded =
            target.protein * 4 + target.carbs * 4 + target.fat * 9;
        expect(
          (folded - target.calories).abs(),
          lessThanOrEqualTo(12),
          reason: 'folded=$folded calories=${target.calories}',
        );
        expect(target.carbs, greaterThanOrEqualTo(0));
      }
    });
  });

  group('演示记录不计入 dayTotals', () {
    test('dayTotals 只汇总非演示记录', () async {
      final DateTime today = dateOnly(DateTime.now());
      MealEntry entry(String id, bool isDemo, double calories) {
        return MealEntry(
          id: id,
          createdAt: today.add(const Duration(hours: 12)),
          mealType: MealType.lunch,
          isDemo: isDemo,
          engine: isDemo ? 'demo' : 'server',
          items: <FoodItem>[
            FoodItem(
              id: '${id}_i',
              name: '米饭',
              portionGrams: 150,
              calories: calories,
              protein: 4,
              carbs: 39,
              fat: 0.4,
            ),
          ],
        );
      }

      SharedPreferences.setMockInitialValues(<String, Object>{
        AppConstants.prefsEntriesKey: jsonEncode(<Map<String, dynamic>>[
          entry('real', false, 500).toJson(),
          entry('demo', true, 900).toJson(),
        ]),
      });
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      final ProviderContainer container = ProviderContainer(
        overrides: <Override>[
          sharedPreferencesProvider.overrideWithValue(prefs),
          secureStoreProvider.overrideWithValue(MemorySecureStore()),
        ],
      );
      addTearDown(container.dispose);
      await container.read(entriesProvider.future);
      final MacroTotals totals = container.read(dayTotalsProvider(today));
      expect(totals.calories, 500);
    });
  });
}

/// setValue 恒返回 false 的假存储，模拟落盘失败。
class _FailingStore extends InMemorySharedPreferencesStore {
  _FailingStore() : super.empty();

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    return false;
  }
}
