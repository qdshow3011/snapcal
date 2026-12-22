import 'package:flutter_test/flutter_test.dart';
import 'package:snapcal/core/constants/app_constants.dart';
import 'package:snapcal/models/app_settings.dart';
import 'package:snapcal/models/meal_models.dart';
import 'package:snapcal/services/meal_repository.dart';
import 'package:snapcal/services/nutrition_prompts.dart';

void main() {
  group('FoodItem JSON 容错解析', () {
    test('字符串数字、缺失字段、负数与百分比置信度', () {
      final FoodItem item = FoodItem.fromJson(
        <String, dynamic>{
          'name': '  番茄炒蛋 ',
          'portion_grams': '180g',
          'calories': '约 215 千卡',
          'protein': '11.0',
          'carbs': null,
          'fat': -3,
          'confidence': 85,
        },
        fallbackId: 'f1',
      );
      expect(item.id, 'f1');
      expect(item.name, '番茄炒蛋');
      expect(item.portionGrams, 180);
      expect(item.calories, 215);
      expect(item.protein, 11.0);
      expect(item.carbs, 0);
      expect(item.fat, 0);
      expect(item.confidence, closeTo(0.85, 0.001));
      expect(item.estimated, isFalse);
    });

    test('缺少 calories 时按蛋白质/碳水 4 kcal、脂肪 9 kcal 估算', () {
      final FoodItem item = FoodItem.fromJson(<String, dynamic>{
        'name': '鸡胸肉',
        'protein': 31,
        'carbs': 0,
        'fat': 3.6,
      });
      expect(item.calories, closeTo(156, 0.001));
      expect(item.id, isNotEmpty);
    });

    test('置信度归一化到 0–1', () {
      expect(normalizeConfidence(0.72), closeTo(0.72, 0.001));
      expect(normalizeConfidence(80), closeTo(0.8, 0.001));
      expect(normalizeConfidence(3), closeTo(0.03, 0.001));
      expect(normalizeConfidence(150), 1.0);
      expect(normalizeConfidence(-1), 0.75);
      expect(normalizeConfidence(double.nan), 0.75);
    });
  });

  group('AnalysisResult JSON 解析与合计校验', () {
    test('以分项之和为准，合计偏差过大时下调置信度并写入 note', () {
      final Map<String, dynamic> raw = <String, dynamic>{
        'items': <Map<String, dynamic>>[
          <String, dynamic>{
            'name': '米饭',
            'portion_grams': 150,
            'calories': 174,
            'protein': 3.9,
            'carbs': 38.7,
            'fat': 0.4,
            'confidence': 0.9,
          },
          <String, dynamic>{
            'name': '煎蛋',
            'portion_grams': 55,
            'calories': 95,
            'protein': 6.5,
            'carbs': 0.5,
            'fat': 7,
            'confidence': 0.8,
          },
        ],
        'total_calories': 999,
        'total_protein': 20,
        'total_carbs': 50,
        'total_fat': 10,
        'confidence': 0.8,
        'health_tip': '  不错  ',
        'note': '',
      };

      final AnalysisResult result = AnalysisResult.fromJson(raw);
      expect(result.items.length, 2);
      expect(result.totals.calories, closeTo(269, 0.001));
      expect(result.totals.protein, closeTo(10.4, 0.001));
      expect(result.totals.carbs, closeTo(39.2, 0.001));
      expect(result.totals.fat, closeTo(7.4, 0.001));
      expect(result.confidence, closeTo(0.68, 0.001));
      expect(result.note, isNotEmpty);
      expect(result.healthTip, '不错');
      expect(result.reportedTotalsDeviation(raw), greaterThan(0.15));
    });

    test('合计与分项一致时偏差为 0 且置信度保持不变', () {
      final Map<String, dynamic> raw = <String, dynamic>{
        'items': <Map<String, dynamic>>[
          <String, dynamic>{
            'name': '苹果',
            'portion_grams': 180,
            'calories': 95,
            'protein': 0.5,
            'carbs': 25,
            'fat': 0.3,
          },
        ],
        'total_calories': 95,
        'total_protein': 0.5,
        'total_carbs': 25,
        'total_fat': 0.3,
        'confidence': 0.9,
        'health_tip': '好',
      };
      final AnalysisResult result = AnalysisResult.fromJson(raw);
      expect(result.reportedTotalsDeviation(raw), closeTo(0, 0.0001));
      expect(result.confidence, closeTo(0.9, 0.001));
      expect(result.note, isEmpty);
    });

    test('items 为空但给了合计时，合成一项「综合估算」', () {
      final AnalysisResult result = AnalysisResult.fromJson(<String, dynamic>{
        'items': <dynamic>[],
        'total_calories': 500,
        'total_protein': 25,
        'total_carbs': 60,
        'total_fat': 18,
        'confidence': 0.6,
      });
      expect(result.items, hasLength(1));
      expect(result.items.single.name, '综合估算');
      expect(result.items.single.estimated, isTrue);
      expect(result.totals.calories, closeTo(500, 0.001));
      expect(result.confidence, closeTo(0.6, 0.001));
    });

    test('既没有 items 也没有合计时抛出 FormatException', () {
      expect(
        () => AnalysisResult.fromJson(<String, dynamic>{'items': <dynamic>[]}),
        throwsA(isA<FormatException>()),
      );
    });

    test('toJson 输出 snake_case 字段且合计为分项之和', () {
      const AnalysisResult result = AnalysisResult(
        items: <FoodItem>[
          FoodItem(
            id: 'a',
            name: '米饭',
            portionGrams: 150,
            calories: 174,
            protein: 3.9,
            carbs: 38.7,
            fat: 0.4,
          ),
        ],
        confidence: 0.85,
        healthTip: '均衡饮食',
        engine: 'gemini',
      );
      final Map<String, dynamic> json = result.toJson();
      expect(json['total_calories'], closeTo(174, 0.001));
      expect(json['total_protein'], closeTo(3.9, 0.001));
      expect(json['health_tip'], '均衡饮食');
      expect(json['engine'], 'gemini');
      expect((json['items'] as List<dynamic>).length, 1);
    });
  });

  group('Markdown fenced JSON 提取', () {
    test('去掉 ```json 围栏', () {
      const String raw = '```json\n{"items": [], "confidence": 0.8}\n```';
      expect(
        NutritionPrompts.extractJsonObject(raw),
        '{"items": [], "confidence": 0.8}',
      );
      expect(NutritionPrompts.parseJsonObject(raw)['confidence'], 0.8);
    });

    test('处理前后说明文字与无语言标记的围栏', () {
      const String raw = '好的，结果如下：\n```\n{"a": {"b": 1}}\n```\n希望有帮助！';
      expect(NutritionPrompts.extractJsonObject(raw), '{"a": {"b": 1}}');
    });

    test('没有围栏时截取第一个 { 到最后一个 }', () {
      const String raw = '结果：{"name": "米饭", "calories": 174} 以上。';
      expect(
        NutritionPrompts.extractJsonObject(raw),
        '{"name": "米饭", "calories": 174}',
      );
    });

    test('无法解析时 parseJsonObject 抛出 FormatException', () {
      expect(
        () => NutritionPrompts.parseJsonObject('不是 JSON'),
        throwsA(isA<FormatException>()),
      );
    });

    test('Prompt 包含餐次与用户补充', () {
      final String prompt = NutritionPrompts.buildAnalyzePrompt(
        mealTypeLabel: '午餐',
        userNote: '少油',
      );
      expect(prompt, contains('午餐'));
      expect(prompt, contains('少油'));
      expect(prompt, contains('烹调油'));
      expect(prompt, contains('"items"'));
    });
  });

  group('MealEntry 与餐次', () {
    test('toJson / fromJson 往返一致', () {
      final DateTime createdAt = DateTime(2026, 12, 22, 12, 30);
      final MealEntry entry = MealEntry(
        id: 'm1',
        createdAt: createdAt,
        mealType: MealType.lunch,
        items: const <FoodItem>[
          FoodItem(
            id: 'i1',
            name: '米饭',
            portionGrams: 150,
            calories: 174,
            protein: 3.9,
            carbs: 38.7,
            fat: 0.4,
          ),
        ],
        note: '少油',
        confidence: 0.82,
        healthTip: '清淡',
        isDemo: true,
        engine: 'demo',
        imagePath: '/tmp/a.jpg',
      );

      final MealEntry restored = MealEntry.fromJson(entry.toJson());
      expect(restored.id, 'm1');
      expect(restored.createdAt, createdAt);
      expect(restored.mealType, MealType.lunch);
      expect(restored.items.single.name, '米饭');
      expect(restored.totals.calories, closeTo(174, 0.001));
      expect(restored.note, '少油');
      expect(restored.confidence, closeTo(0.82, 0.001));
      expect(restored.healthTip, '清淡');
      expect(restored.isDemo, isTrue);
      expect(restored.engine, 'demo');
      expect(restored.imagePath, '/tmp/a.jpg');
    });

    test('脏数据容错：ISO 时间、中文餐次、字符串数字、缺失 id', () {
      final MealEntry entry = MealEntry.fromJson(<String, dynamic>{
        'created_at': '2026-12-22T08:15:00.000Z',
        'meal_type': '早餐',
        'confidence': '0.9',
        'items': <Map<String, dynamic>>[
          <String, dynamic>{
            'name': '豆浆',
            'calories': '80',
            'protein': 8,
          },
        ],
      });
      expect(entry.id, isNotEmpty);
      expect(entry.mealType, MealType.breakfast);
      expect(entry.items.single.calories, closeTo(80, 0.001));
      expect(entry.totals.protein, closeTo(8, 0.001));
      expect(entry.createdAt.isUtc, isFalse);
      expect(entry.createdAt.toUtc(), DateTime.utc(2026, 12, 22, 8, 15));
    });

    test('MealType.fromStorage 与 forTime', () {
      expect(MealType.fromStorage('lunch'), MealType.lunch);
      expect(MealType.fromStorage('晚餐'), MealType.dinner);
      expect(MealType.fromStorage('unknown'), MealType.lunch);
      expect(MealType.forTime(DateTime(2026, 12, 22, 8)), MealType.breakfast);
      expect(MealType.forTime(DateTime(2026, 12, 22, 12)), MealType.lunch);
      expect(MealType.forTime(DateTime(2026, 12, 22, 19)), MealType.dinner);
      expect(MealType.forTime(DateTime(2026, 12, 22, 23)), MealType.snack);
    });

    test('summaryTitle 在前两项之后显示「等 N 项」', () {
      const List<FoodItem> items = <FoodItem>[
        FoodItem(
          id: '1',
          name: '米饭',
          portionGrams: 100,
          calories: 116,
          protein: 2.6,
          carbs: 25.8,
          fat: 0.3,
        ),
        FoodItem(
          id: '2',
          name: '番茄炒蛋',
          portionGrams: 180,
          calories: 215,
          protein: 11,
          carbs: 10,
          fat: 14.5,
        ),
        FoodItem(
          id: '3',
          name: '西兰花',
          portionGrams: 150,
          calories: 105,
          protein: 6,
          carbs: 9,
          fat: 5,
        ),
      ];
      final MealEntry entry = MealEntry(
        id: 'm2',
        createdAt: DateTime(2026, 12, 22),
        mealType: MealType.lunch,
        items: items,
      );
      expect(entry.summaryTitle, '米饭、番茄炒蛋 等 3 项');
    });
  });

  group('AppSettings 与导出', () {
    test('脏数据回退默认值', () {
      final AppSettings settings = AppSettings.fromJson(<String, dynamic>{
        'engine': 'gemini',
        'gemini_api_key': 'k',
        'gemini_model': '',
        'daily_target': <String, dynamic>{
          'calories': -5,
          'protein': 'abc',
        },
        'profile': <String, dynamic>{
          'gender': 'female',
          'age': '31',
          'height_cm': '165.5',
          'weight_kg': 58,
          'activity_level': 'moderate',
          'goal': '减脂',
        },
      });
      expect(settings.engine, RecognitionEngine.gemini);
      expect(settings.geminiApiKey, 'k');
      expect(settings.geminiModel, AppConstants.defaultGeminiModel);
      expect(settings.dailyTarget, DailyTarget.defaults);
      expect(settings.profile.gender, Gender.female);
      expect(settings.profile.age, 31);
      expect(settings.profile.heightCm, 165.5);
      expect(settings.profile.activityLevel, ActivityLevel.moderate);
      expect(settings.profile.goal, FitnessGoal.lose);
    });

    test('导出 JSON 不包含任何 API Key', () {
      const AppSettings settings = AppSettings(
        engine: RecognitionEngine.gemini,
        geminiApiKey: 'secret-gemini-key',
        openaiApiKey: 'secret-openai-key',
        supabaseAnonKey: 'secret-anon-key',
        supabaseUrl: 'https://example.supabase.co',
      );
      final String json = buildExportJson(
        entries: const <MealEntry>[],
        settings: settings,
      );
      expect(json.contains('secret-gemini-key'), isFalse);
      expect(json.contains('secret-openai-key'), isFalse);
      expect(json.contains('secret-anon-key'), isFalse);
      expect(json.contains('"secrets_included": false'), isTrue);
      expect(json.contains('https://example.supabase.co'), isTrue);
    });
  });
}
