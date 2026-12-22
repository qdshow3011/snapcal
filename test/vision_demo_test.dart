import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:snapcal/models/meal_models.dart';
import 'package:snapcal/services/nutrition_prompts.dart';
import 'package:snapcal/services/vision_nutrition_service.dart';

void main() {
  final DemoVisionNutritionService service = DemoVisionNutritionService();
  final Uint8List fakeImage = Uint8List.fromList(List<int>.filled(2048, 7));

  group('DemoVisionNutritionService', () {
    test('analyze 返回完整、合计一致且标记为演示数据的午餐', () async {
      final AnalysisResult result = await service.analyze(
        imageBytes: fakeImage,
        mimeType: 'image/jpeg',
        mealType: MealType.lunch,
        note: null,
      );

      expect(result.isDemo, isTrue);
      expect(result.engine, 'demo');
      expect(result.items.length, greaterThanOrEqualTo(3));
      expect(result.healthTip, isNotEmpty);
      expect(result.confidence, inInclusiveRange(0.5, 0.95));

      final MacroTotals totals = result.totals;
      expect(totals.calories, greaterThan(300));
      expect(totals.protein, greaterThan(10));
      // 合计必须等于分项之和（toJson 时重新汇总）。
      final Map<String, dynamic> json = result.toJson();
      expect(json['total_calories'], closeTo(totals.calories, 0.001));
      expect(result.reportedTotalsDeviation(json), closeTo(0, 0.0001));
    });

    test('补充「米饭减半」只缩减米饭', () async {
      final AnalysisResult normal = await service.analyze(
        imageBytes: fakeImage,
        mimeType: 'image/jpeg',
        mealType: MealType.lunch,
      );
      final AnalysisResult half = await service.analyze(
        imageBytes: fakeImage,
        mimeType: 'image/jpeg',
        mealType: MealType.lunch,
        note: '米饭减半',
      );

      FoodItem findRice(AnalysisResult result) =>
          result.items.firstWhere((FoodItem item) => item.name.contains('米饭'));

      final FoodItem normalRice = findRice(normal);
      final FoodItem halfRice = findRice(half);
      expect(halfRice.calories, closeTo(normalRice.calories / 2, 1.0));
      expect(half.totalCaloriesLessThan(normal), isTrue);
    });

    test('补充「少油」会明显降低烹调油的热量', () async {
      final AnalysisResult normal = await service.analyze(
        imageBytes: fakeImage,
        mimeType: 'image/jpeg',
        mealType: MealType.lunch,
      );
      final AnalysisResult lessOil = await service.analyze(
        imageBytes: fakeImage,
        mimeType: 'image/jpeg',
        mealType: MealType.lunch,
        note: '少油',
      );

      final int normalOil = normal.items
          .where((FoodItem item) => item.name.contains('油'))
          .fold<int>(
              0, (int sum, FoodItem item) => sum + item.calories.round());
      final int lessOilCalories = lessOil.items
          .where((FoodItem item) => item.name.contains('油'))
          .fold<int>(
              0, (int sum, FoodItem item) => sum + item.calories.round());

      expect(normalOil, greaterThan(0));
      expect(lessOilCalories, lessThan(normalOil));
    });

    test('refine 「不要煎蛋」会移除对应菜品，其余保留', () async {
      final AnalysisResult breakfast = await service.analyze(
        imageBytes: fakeImage,
        mimeType: 'image/jpeg',
        mealType: MealType.breakfast,
      );
      final int before = breakfast.items.length;
      final AnalysisResult refined = await service.refine(
        previous: breakfast,
        instruction: '不要煎蛋',
        imageBytes: fakeImage,
        mimeType: 'image/jpeg',
        mealType: MealType.breakfast,
      );

      expect(refined.items.length, before - 1);
      expect(
        refined.items.any((FoodItem item) => item.name.contains('煎蛋')),
        isFalse,
      );
      expect(refined.isDemo, isTrue);
      expect(refined.note, contains('不要煎蛋'));
    });

    test('refine 「只吃一半」整体减半', () async {
      final AnalysisResult lunch = await service.analyze(
        imageBytes: fakeImage,
        mimeType: 'image/jpeg',
        mealType: MealType.lunch,
      );
      final AnalysisResult refined = await service.refine(
        previous: lunch,
        instruction: '只吃一半',
        imageBytes: fakeImage,
        mimeType: 'image/jpeg',
        mealType: MealType.lunch,
      );
      expect(
        refined.totals.calories,
        closeTo(lunch.totals.calories / 2, 4.0),
      );
    });
  });

  group('NutritionPrompts.refine', () {
    test('包含上一版 JSON 与用户的新要求', () {
      final String prompt = NutritionPrompts.buildRefinePrompt(
        mealTypeLabel: '午餐',
        previousResult: const <String, dynamic>{'total_calories': 500},
        instruction: '米饭只吃了一半',
        userNote: '少油',
      );
      expect(prompt, contains('米饭只吃了一半'));
      expect(prompt, contains('"total_calories"'));
      expect(prompt, contains('少油'));
      expect(prompt, contains('"items"'));
    });
  });
}

extension on AnalysisResult {
  bool totalCaloriesLessThan(AnalysisResult other) {
    return totals.calories < other.totals.calories;
  }
}
