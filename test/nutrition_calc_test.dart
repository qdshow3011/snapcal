import 'package:flutter_test/flutter_test.dart';
import 'package:snapcal/core/utils/nutrition_calc.dart';
import 'package:snapcal/models/meal_models.dart';

void main() {
  group('Mifflin-St Jeor BMR', () {
    test('男性 80kg / 180cm / 30岁 等于 1780', () {
      final double bmr = NutritionCalc.bmrMifflinStJeor(
        gender: Gender.male,
        weightKg: 80,
        heightCm: 180,
        age: 30,
      );
      expect(bmr, closeTo(1780, 0.001));
    });

    test('女性 60kg / 165cm / 30岁 等于 1320.25', () {
      final double bmr = NutritionCalc.bmrMifflinStJeor(
        gender: Gender.female,
        weightKg: 60,
        heightCm: 165,
        age: 30,
      );
      expect(bmr, closeTo(1320.25, 0.001));
    });

    test('未指定性别时取男女平均值', () {
      final double male = NutritionCalc.bmrMifflinStJeor(
        gender: Gender.male,
        weightKg: 70,
        heightCm: 172,
        age: 35,
      );
      final double female = NutritionCalc.bmrMifflinStJeor(
        gender: Gender.female,
        weightKg: 70,
        heightCm: 172,
        age: 35,
      );
      final double unspecified = NutritionCalc.bmrMifflinStJeor(
        gender: Gender.unspecified,
        weightKg: 70,
        heightCm: 172,
        age: 35,
      );
      expect(unspecified, closeTo((male + female) / 2, 0.001));
    });
  });

  group('TDEE 与三大营养素配比', () {
    const UserProfile maintainProfile = UserProfile(
      gender: Gender.male,
      age: 30,
      heightCm: 180,
      weightKg: 80,
      activityLevel: ActivityLevel.moderate,
      goal: FitnessGoal.maintain,
    );

    test('中等活动男性的 BMR 与 TDEE', () {
      expect(
          NutritionCalc.bmrForProfile(maintainProfile), closeTo(1780, 0.001));
      expect(
        NutritionCalc.tdeeForProfile(maintainProfile),
        closeTo(2759, 0.001),
      );
    });

    test('维持目标：热量 = TDEE，蛋白 1.6g/kg，脂肪 25% 热量，碳水补足', () {
      final DailyTarget target =
          NutritionCalc.recommendedTarget(maintainProfile);
      expect(target.calories, closeTo(2759, 0.001));
      expect(target.protein, closeTo(128, 0.001));
      expect(target.fat, closeTo(77, 0.001));
      expect(target.carbs, closeTo(389, 0.001));
    });

    test('减脂目标：20% 热量缺口，蛋白 2.0g/kg', () {
      const UserProfile profile = UserProfile(
        gender: Gender.male,
        age: 30,
        heightCm: 180,
        weightKg: 80,
        activityLevel: ActivityLevel.moderate,
        goal: FitnessGoal.lose,
      );
      final DailyTarget target = NutritionCalc.recommendedTarget(profile);
      expect(target.calories, closeTo(2207, 0.001));
      expect(target.protein, closeTo(160, 0.001));
      expect(target.fat, closeTo(61, 0.001));
      expect(target.carbs, closeTo(255, 0.001));
    });

    test('增肌目标：10% 热量盈余，蛋白 1.8g/kg', () {
      const UserProfile profile = UserProfile(
        gender: Gender.male,
        age: 30,
        heightCm: 180,
        weightKg: 80,
        activityLevel: ActivityLevel.moderate,
        goal: FitnessGoal.gain,
      );
      final DailyTarget target = NutritionCalc.recommendedTarget(profile);
      expect(target.calories, closeTo(3035, 0.001));
      expect(target.protein, closeTo(144, 0.001));
      expect(target.fat, closeTo(84, 0.001));
      expect(target.carbs, closeTo(426, 0.001));
    });

    test('减脂目标受安全下限约束：女性不低于 1200 千卡且不超过 TDEE', () {
      const UserProfile normalFemale = UserProfile(
        gender: Gender.female,
        age: 30,
        heightCm: 165,
        weightKg: 60,
        activityLevel: ActivityLevel.light,
        goal: FitnessGoal.lose,
      );
      expect(
        NutritionCalc.recommendedTarget(normalFemale).calories,
        closeTo(1452, 0.001),
      );

      const UserProfile tinyFemale = UserProfile(
        gender: Gender.female,
        age: 60,
        heightCm: 150,
        weightKg: 45,
        activityLevel: ActivityLevel.sedentary,
        goal: FitnessGoal.lose,
      );
      // TDEE = round(926.5 × 1.2) = 1112；减脂目标不能超过 TDEE。
      expect(
        NutritionCalc.recommendedTarget(tinyFemale).calories,
        closeTo(1112, 0.001),
      );
    });
  });

  group('份量缩放', () {
    const FoodItem rice = FoodItem(
      id: 'i1',
      name: '米饭',
      portionGrams: 150,
      calories: 174,
      protein: 3.9,
      carbs: 38.7,
      fat: 0.4,
    );

    test('FoodItem.scaled 按倍率缩放并四舍五入', () {
      final FoodItem half = rice.scaled(0.5);
      expect(half.portionGrams, closeTo(75, 0.001));
      expect(half.calories, closeTo(87, 0.001));
      expect(half.protein, closeTo(2.0, 0.001));
      expect(half.carbs, closeTo(19.4, 0.001));
      expect(half.fat, closeTo(0.2, 0.001));
      expect(half.id, rice.id);
      expect(half.name, rice.name);

      final FoodItem doublePortion = rice.scaled(2.0);
      expect(doublePortion.portionGrams, closeTo(300, 0.001));
      expect(doublePortion.calories, closeTo(348, 0.001));
      expect(doublePortion.protein, closeTo(7.8, 0.001));
      expect(doublePortion.carbs, closeTo(77.4, 0.001));
    });

    test('非法倍率回退为 1 倍', () {
      expect(rice.scaled(0).calories, closeTo(174, 0.001));
      expect(rice.scaled(-2).portionGrams, closeTo(150, 0.001));
    });

    test('MacroTotals 与 AnalysisResult 的缩放', () {
      const FoodItem egg = FoodItem(
        id: 'i2',
        name: '煎蛋',
        portionGrams: 55,
        calories: 95,
        protein: 6.5,
        carbs: 0.5,
        fat: 7,
      );
      const AnalysisResult result = AnalysisResult(
        items: <FoodItem>[rice, egg],
        confidence: 0.8,
        healthTip: '测试建议',
      );

      final MacroTotals totals = result.totals;
      expect(totals.calories, closeTo(269, 0.001));
      expect(totals.protein, closeTo(10.4, 0.001));
      expect(totals.carbs, closeTo(39.2, 0.001));
      expect(totals.fat, closeTo(7.4, 0.001));

      final AnalysisResult scaled = NutritionCalc.scaleAnalysis(result, 1.5);
      expect(scaled.items[0].calories, closeTo(261, 0.001));
      expect(scaled.items[1].protein, closeTo(9.8, 0.001));
      expect(scaled.confidence, 0.8);
      expect(scaled.healthTip, '测试建议');
      expect(
        NutritionCalc.scaleTotals(totals, 0.5).calories,
        closeTo(135, 0.001),
      );
    });
  });
}
