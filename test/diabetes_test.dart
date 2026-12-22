import 'package:flutter_test/flutter_test.dart';
import 'package:snapcal/models/diabetes_models.dart';
import 'package:snapcal/models/meal_models.dart';

MealEntry mealAt(
  DateTime time, {
  required double carbs,
  String name = '鸡胸肉',
  bool isDemo = false,
  bool deleted = false,
}) {
  return MealEntry(
    id: 'm_${time.millisecondsSinceEpoch}_$name',
    createdAt: time,
    mealType: MealType.lunch,
    isDemo: isDemo,
    deleted: deleted,
    items: <FoodItem>[
      FoodItem(
        id: 'i_$name',
        name: name,
        portionGrams: 100,
        calories: carbs * 4,
        protein: 0,
        carbs: carbs,
        fat: 0,
      ),
    ],
  );
}

void main() {
  group('碳水预算', () {
    test('默认按总热量 45% 折算', () {
      // 2000 kcal * 45% / 4 = 225 g
      expect(CarbBudget.autoBudgetGrams(2000), 225);
      expect(CarbBudget.autoBudgetGrams(0), 0);
    });

    test('手调优先于自动', () {
      expect(
        CarbBudget.effectiveBudgetGrams(
          dailyCalorieTarget: 2000,
          manualGrams: 150,
        ),
        150,
      );
      expect(
        CarbBudget.effectiveBudgetGrams(dailyCalorieTarget: 2000),
        225,
      );
      expect(
        CarbBudget.effectiveBudgetGrams(
          dailyCalorieTarget: 2000,
          manualGrams: 0,
        ),
        225,
      );
    });

    test('单餐预算为每日三分之一', () {
      expect(CarbBudget.perMealBudgetGrams(225), 75);
    });
  });

  group('高 GI 词表', () {
    test('常见高 GI 命中', () {
      for (final String name in <String>[
        '白米饭',
        '小米粥',
        '牛肉面条',
        '可乐',
        '奶茶',
        '奶油蛋糕',
        '馒头',
        '蛋炒饭',
        '方便面',
      ]) {
        expect(HighGiFoods.isHighGi(name), isTrue, reason: name);
      }
    });

    test('低 GI/粗粮豁免与普通菜不误报', () {
      for (final String name in <String>[
        '糙米饭',
        '杂粮粥',
        '全麦面包',
        '无糖可乐',
        '清蒸鲈鱼',
        '西兰花',
        '鸡胸肉',
        '凉拌黄瓜',
      ]) {
        expect(HighGiFoods.isHighGi(name), isFalse, reason: name);
      }
    });
  });

  group('周报统计', () {
    final DateTime end = DateTime(2026, 12, 22);

    test('达标率/血糖均值波动/问题餐次', () {
      final List<MealEntry> entries = <MealEntry>[
        // 12-22: 60+50=110 <= 150 达标
        mealAt(DateTime(2026, 12, 22, 8), carbs: 60, name: '燕麦'),
        mealAt(DateTime(2026, 12, 22, 12), carbs: 50),
        // 12-21: 200 > 150 超预算，且单餐超 50 且含高 GI
        mealAt(DateTime(2026, 12, 21, 12), carbs: 200, name: '白米饭'),
        // 12-20: 含高 GI 但碳水不高 -> 问题餐次
        mealAt(DateTime(2026, 12, 20, 12), carbs: 30, name: '可乐'),
        // 范围外与演示/删除不计
        mealAt(DateTime(2026, 12, 10, 12), carbs: 500, name: '白米饭'),
        mealAt(DateTime(2026, 12, 22, 18), carbs: 500, isDemo: true),
        mealAt(DateTime(2026, 12, 22, 19), carbs: 500, deleted: true),
      ];
      final List<GlucoseEntry> glucose = <GlucoseEntry>[
        GlucoseEntry(
          id: 'g1',
          valueMmol: 6.0,
          kind: GlucoseKind.fasting,
          measuredAt: DateTime(2026, 12, 22, 7),
        ),
        GlucoseEntry(
          id: 'g2',
          valueMmol: 9.0,
          kind: GlucoseKind.postmeal,
          measuredAt: DateTime(2026, 12, 22, 13),
        ),
        GlucoseEntry(
          id: 'g3',
          valueMmol: 20,
          kind: GlucoseKind.random,
          measuredAt: DateTime(2026, 12, 1, 13),
        ),
      ];
      final WeeklyReport report = WeeklyReport.build(
        entries: entries,
        glucose: glucose,
        dailyBudgetGrams: 150,
        endDay: end,
      );
      expect(report.days.length, 7);
      // 有记录 3 天，达标 2 天（12-22、12-20）
      expect(report.carbComplianceRate, closeTo(2 / 3, 0.001));
      expect(report.glucoseCount, 2);
      expect(report.glucoseAverage, 7.5);
      expect(report.glucoseMin, 6.0);
      expect(report.glucoseMax, 9.0);
      expect(report.glucoseRange, 3.0);
      // 问题餐次：12-22 早餐 60>50、12-21 白米饭、12-20 可乐
      expect(report.problemMeals.length, 3);
      expect(report.problemMeals.first.createdAt.day, 22);
    });

    test('无记录时达标率为 null、血糖为空', () {
      final WeeklyReport report = WeeklyReport.build(
        entries: const <MealEntry>[],
        glucose: const <GlucoseEntry>[],
        dailyBudgetGrams: 225,
        endDay: end,
      );
      expect(report.carbComplianceRate, isNull);
      expect(report.glucoseAverage, isNull);
      expect(report.problemMeals, isEmpty);
    });
  });

  group('糖尿病档案 JSON', () {
    test('开关与类型往返', () {
      const UserProfile profile = UserProfile(
        diabetesEnabled: true,
        diabetesType: DiabetesType.gestational,
      );
      final UserProfile parsed = UserProfile.fromJson(profile.toJson());
      expect(parsed.diabetesEnabled, isTrue);
      expect(parsed.diabetesType, DiabetesType.gestational);
      // 旧数据缺字段回退默认。
      final UserProfile legacy =
          UserProfile.fromJson(<String, dynamic>{'age': 40});
      expect(legacy.diabetesEnabled, isFalse);
      expect(legacy.diabetesType, DiabetesType.type2);
    });
  });
}
