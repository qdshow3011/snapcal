import 'dart:math' as math;

import '../../models/meal_models.dart';

/// 营养计算工具：Mifflin-St Jeor BMR / TDEE、三大营养素目标推荐、份量缩放。
class NutritionCalc {
  NutritionCalc._();

  /// Mifflin-St Jeor 基础代谢公式（kcal/天）。
  /// 男性：10w + 6.25h − 5a + 5；女性：10w + 6.25h − 5a − 161；
  /// 未指定性别时取两者平均值（−78）。
  static double bmrMifflinStJeor({
    required Gender gender,
    required double weightKg,
    required double heightCm,
    required int age,
  }) {
    final base = 10 * weightKg + 6.25 * heightCm - 5 * age;
    switch (gender) {
      case Gender.male:
        return math.max(0, base + 5);
      case Gender.female:
        return math.max(0, base - 161);
      case Gender.unspecified:
        return math.max(0, base - 78);
    }
  }

  static double bmrForProfile(UserProfile profile) {
    return bmrMifflinStJeor(
      gender: profile.gender,
      weightKg: profile.weightKg,
      heightCm: profile.heightCm,
      age: profile.age,
    );
  }

  /// 每日总消耗（TDEE）= BMR × 活动系数，取整到 1 kcal。
  static double tdee(double bmr, ActivityLevel level) {
    return roundTo(bmr * level.factor, 0);
  }

  static double tdeeForProfile(UserProfile profile) {
    return tdee(bmrForProfile(profile), profile.activityLevel);
  }

  /// 根据身体信息与目标推荐每日热量与三大营养素。
  ///
  /// - 热量：减脂 = TDEE × 0.8（女性不低于 1200、男性不低于 1500，
  ///   且不低于 TDEE）；维持 = TDEE；增肌 = TDEE × 1.1。
  /// - 蛋白质：减脂 2.0 g/kg、维持 1.6 g/kg、增肌 1.8 g/kg（下限 40 g）。
  /// - 脂肪：热量 × 25% ÷ 9（下限 0.6 g/kg）。
  /// - 碳水：剩余热量 ÷ 4（余量，不设硬下限）；蛋白+脂肪折算超标时等比缩，
  ///   保证三大营养素折算热量 ≈ 目标热量。
  static DailyTarget recommendedTarget(UserProfile profile) {
    final tdeeValue = tdeeForProfile(profile);
    double calories;
    switch (profile.goal) {
      case FitnessGoal.lose:
        final floor = profile.gender == Gender.male ? 1500.0 : 1200.0;
        calories = math.max(
          tdeeValue * 0.8,
          math.min(floor, tdeeValue),
        );
      case FitnessGoal.maintain:
        calories = tdeeValue;
      case FitnessGoal.gain:
        calories = tdeeValue * 1.1;
    }
    calories = roundTo(calories, 0);

    final double proteinPerKg;
    switch (profile.goal) {
      case FitnessGoal.lose:
        proteinPerKg = 2.0;
      case FitnessGoal.maintain:
        proteinPerKg = 1.6;
      case FitnessGoal.gain:
        proteinPerKg = 1.8;
    }
    var protein = math.max(profile.weightKg * proteinPerKg, 40.0);
    var fat = math.max(calories * 0.25 / 9, profile.weightKg * 0.6).toDouble();
    final proteinFatCalories = protein * 4 + fat * 9;
    if (proteinFatCalories > calories && proteinFatCalories > 0) {
      final scale = calories / proteinFatCalories;
      protein *= scale;
      fat *= scale;
    }
    protein = roundTo(protein, 0);
    fat = roundTo(fat, 0);
    final rawCarbs = (calories - protein * 4 - fat * 9) / 4;
    final carbs = roundTo(math.max(rawCarbs, 0), 0);

    return DailyTarget(
      calories: calories,
      protein: protein,
      carbs: carbs,
      fat: fat,
    );
  }

  // ---- 份量缩放 ----

  static FoodItem scaleFoodItem(FoodItem item, double factor) {
    return item.scaled(factor);
  }

  static MacroTotals scaleTotals(MacroTotals totals, double factor) {
    return totals.scaled(factor);
  }

  static AnalysisResult scaleAnalysis(AnalysisResult result, double factor) {
    return result.scaled(factor);
  }

  // ---- 展示辅助 ----

  /// 已摄入 / 目标的比例（可以为 0，超过 1 时保留真实比例）。
  static double ratio(double consumed, double target) {
    if (target <= 0 || target.isNaN || consumed.isNaN) return 0;
    final value = consumed / target;
    if (value.isNaN || value.isInfinite) return 0;
    return value < 0 ? 0 : value;
  }

  static String formatNumber(double value) {
    if (value.isNaN || value.isInfinite) return '0';
    final rounded = value.round();
    if ((value - rounded).abs() < 0.05) {
      return _withThousands(rounded);
    }
    return value.toStringAsFixed(1);
  }

  static String _withThousands(int value) {
    final negative = value < 0;
    final digits = value.abs().toString();
    final buffer = StringBuffer();
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) buffer.write(',');
      buffer.write(digits[i]);
    }
    return negative ? '-$buffer' : buffer.toString();
  }
}
