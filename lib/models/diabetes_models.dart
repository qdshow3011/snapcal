import 'dart:math' as math;

import '../core/utils/date_utils.dart';
import 'meal_models.dart';

/// 血糖测量类型。
enum GlucoseKind {
  fasting('fasting', '空腹'),
  postmeal('postmeal', '餐后'),
  random('random', '随机');

  const GlucoseKind(this.storageValue, this.label);

  final String storageValue;
  final String label;

  static GlucoseKind fromStorage(Object? value) {
    final raw = value?.toString().trim().toLowerCase() ?? '';
    for (final kind in GlucoseKind.values) {
      if (kind.storageValue == raw || kind.name == raw || kind.label == value) {
        return kind;
      }
    }
    return GlucoseKind.random;
  }
}

/// 一条血糖记录（手动录入，mmol/L）。同步字段与服务器契约一致。
class GlucoseEntry {
  GlucoseEntry({
    required this.id,
    required this.valueMmol,
    required this.kind,
    required this.measuredAt,
    this.note = '',
    DateTime? updatedAt,
    this.deleted = false,
  }) : updatedAt = updatedAt ?? measuredAt;

  final String id;
  final double valueMmol;
  final GlucoseKind kind;
  final DateTime measuredAt;
  final String note;
  final DateTime updatedAt;
  final bool deleted;

  GlucoseEntry copyWith({
    double? valueMmol,
    GlucoseKind? kind,
    DateTime? measuredAt,
    String? note,
    DateTime? updatedAt,
    bool? deleted,
  }) {
    return GlucoseEntry(
      id: id,
      valueMmol: valueMmol ?? this.valueMmol,
      kind: kind ?? this.kind,
      measuredAt: measuredAt ?? this.measuredAt,
      note: note ?? this.note,
      updatedAt: updatedAt ?? this.updatedAt,
      deleted: deleted ?? this.deleted,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'value_mmol': valueMmol,
      'kind': kind.storageValue,
      'measured_at': measuredAt.toIso8601String(),
      'note': note,
      'updated_at': updatedAt.toIso8601String(),
      'deleted': deleted,
    };
  }

  factory GlucoseEntry.fromJson(Map<String, dynamic> json) {
    final measuredAt =
        jsonToDate(json['measured_at'] ?? json['measuredAt']) ?? DateTime.now();
    final id = jsonToString(json['id']);
    return GlucoseEntry(
      id: id.isEmpty ? generateLocalId('g') : id,
      valueMmol: jsonToDouble(
        json['value_mmol'] ?? json['valueMmol'] ?? json['value'],
        fallback: 0,
        min: 0,
        max: 50,
      ),
      kind: GlucoseKind.fromStorage(json['kind']),
      measuredAt: measuredAt,
      note: jsonToString(json['note']),
      updatedAt:
          jsonToDate(json['updated_at'] ?? json['updatedAt']) ?? measuredAt,
      deleted: jsonToBool(json['deleted']),
    );
  }
}

/// 内置常见高 GI 食物词表：匹配餐食条目名做克制提示（非诊断）。
class HighGiFoods {
  HighGiFoods._();

  static const List<String> keywords = <String>[
    '白米饭',
    '米饭',
    '白粥',
    '稀饭',
    '粥',
    '面条',
    '挂面',
    '方便面',
    '泡面',
    '馒头',
    '白面包',
    '吐司',
    '包子',
    '饺子',
    '馄饨',
    '年糕',
    '汤圆',
    '粽子',
    '含糖饮料',
    '可乐',
    '雪碧',
    '奶茶',
    '果汁',
    '汽水',
    '蛋糕',
    '甜点',
    '饼干',
    '糖果',
    '巧克力',
    '冰淇淋',
    '雪糕',
    '蜂蜜',
    '白糖',
    '红糖',
    '西瓜',
    '荔枝',
    '龙眼',
    '葡萄干',
    '红枣',
    '蜜饯',
    '薯片',
    '油条',
    '炒饭',
    '盖饭',
    '煲仔饭',
    '糯米',
    '糍粑',
    '烧饼',
    '油饼',
    '煎饼果子',
    '凉皮',
    '米线',
    '米粉',
    '河粉',
    '粉丝',
    '土豆泥',
    '南瓜饼',
    '甜玉米',
  ];

  /// 条目名是否命中高 GI 词表。粗粮/杂粮/全麦/糙米等低 GI 表述优先豁免。
  static bool isHighGi(String foodName) {
    final name = foodName.trim();
    if (name.isEmpty) return false;
    const List<String> exemptions = <String>[
      '糙米',
      '杂粮',
      '全麦',
      '荞麦',
      '燕麦',
      '玉米面',
      '黑米',
      '藜麦',
      '无糖',
      '低糖',
      '代糖',
    ];
    for (final word in exemptions) {
      if (name.contains(word)) return false;
    }
    for (final keyword in keywords) {
      if (name.contains(keyword)) return true;
    }
    return false;
  }

  static List<FoodItem> highGiItems(MealEntry entry) {
    return entry.items.where((item) => isHighGi(item.name)).toList();
  }

  static bool entryHasHighGi(MealEntry entry) =>
      entry.items.any((item) => isHighGi(item.name));

  /// 克制提示文案。
  static const String hint = '含升糖较快的食物，可留意份量与搭配';
}

/// 每日碳水预算：默认按总热量目标 45% 折算（碳水 4 kcal/g），可手调。
class CarbBudget {
  CarbBudget._();

  static const double defaultCarbCalorieRatio = 0.45;

  static double autoBudgetGrams(double dailyCalorieTarget) {
    if (dailyCalorieTarget <= 0 || !dailyCalorieTarget.isFinite) return 0;
    return roundTo(dailyCalorieTarget * defaultCarbCalorieRatio / 4, 0);
  }

  /// 生效预算：手调值优先，否则自动折算。
  static double effectiveBudgetGrams({
    required double dailyCalorieTarget,
    double? manualGrams,
  }) {
    if (manualGrams != null && manualGrams > 0) return manualGrams;
    return autoBudgetGrams(dailyCalorieTarget);
  }

  /// 单餐预算：按三餐均分每日预算（周报问题餐次判定用）。
  static double perMealBudgetGrams(double dailyBudgetGrams) {
    if (dailyBudgetGrams <= 0) return 0;
    return roundTo(dailyBudgetGrams / 3, 1);
  }
}

/// 一天碳水摄入 vs 预算。
class DayCarbStat {
  const DayCarbStat({
    required this.day,
    required this.carbsGrams,
    required this.budgetGrams,
    required this.mealCount,
  });

  final DateTime day;
  final double carbsGrams;
  final double budgetGrams;
  final int mealCount;

  bool get hasMeals => mealCount > 0;
  bool get withinBudget => budgetGrams > 0 && carbsGrams <= budgetGrams;
  double get ratio =>
      budgetGrams <= 0 ? 0 : math.max(0, carbsGrams / budgetGrams);
}

/// 周报统计（近 7 日）：碳水达标率、血糖均值/波动、问题餐次。
class WeeklyReport {
  const WeeklyReport({
    required this.days,
    required this.carbComplianceRate,
    required this.glucoseCount,
    required this.glucoseAverage,
    required this.glucoseMin,
    required this.glucoseMax,
    required this.problemMeals,
    required this.dailyBudgetGrams,
  });

  final List<DayCarbStat> days;

  /// 有记录天数中碳水未超预算的比例 0–1；无记录时为 null。
  final double? carbComplianceRate;
  final int glucoseCount;
  final double? glucoseAverage;
  final double? glucoseMin;
  final double? glucoseMax;

  /// 碳水超单餐预算或含高 GI 食物的餐次（时间倒序）。
  final List<MealEntry> problemMeals;
  final double dailyBudgetGrams;

  double? get glucoseRange {
    if (glucoseMin == null || glucoseMax == null) return null;
    return roundTo(glucoseMax! - glucoseMin!, 1);
  }

  static WeeklyReport build({
    required List<MealEntry> entries,
    required List<GlucoseEntry> glucose,
    required double dailyBudgetGrams,
    DateTime? endDay,
    int dayCount = 7,
  }) {
    final DateTime end = dateOnly(endDay ?? DateTime.now());
    final List<DateTime> days = recentDays(end, count: dayCount);
    final DateTime rangeStart = days.first;
    final DateTime rangeEnd = DateTime(end.year, end.month, end.day + 1);

    bool inRange(DateTime time) =>
        !time.isBefore(rangeStart) && time.isBefore(rangeEnd);

    final List<MealEntry> visible = entries
        .where((entry) =>
            !entry.deleted && !entry.isDemo && inRange(entry.createdAt))
        .toList();

    final List<DayCarbStat> dayStats = days.map((day) {
      final List<MealEntry> dayMeals =
          visible.where((entry) => isSameDay(entry.createdAt, day)).toList();
      final double carbs = dayMeals.fold<double>(
        0,
        (sum, entry) => sum + entry.totals.carbs,
      );
      return DayCarbStat(
        day: day,
        carbsGrams: roundTo(carbs, 1),
        budgetGrams: dailyBudgetGrams,
        mealCount: dayMeals.length,
      );
    }).toList();

    final List<DayCarbStat> recordedDays =
        dayStats.where((stat) => stat.hasMeals).toList();
    final double? compliance = recordedDays.isEmpty
        ? null
        : recordedDays.where((stat) => stat.withinBudget).length /
            recordedDays.length;

    final List<GlucoseEntry> rangeGlucose = glucose
        .where((entry) =>
            !entry.deleted && entry.valueMmol > 0 && inRange(entry.measuredAt))
        .toList();
    double? average;
    double? minValue;
    double? maxValue;
    if (rangeGlucose.isNotEmpty) {
      final List<double> values =
          rangeGlucose.map((entry) => entry.valueMmol).toList();
      average = roundTo(
        values.fold<double>(0, (sum, value) => sum + value) / values.length,
        1,
      );
      minValue = values.reduce(math.min);
      maxValue = values.reduce(math.max);
    }

    final double perMeal = CarbBudget.perMealBudgetGrams(dailyBudgetGrams);
    final List<MealEntry> problems = visible.where((entry) {
      final bool overCarbs = perMeal > 0 && entry.totals.carbs > perMeal;
      return overCarbs || HighGiFoods.entryHasHighGi(entry);
    }).toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

    return WeeklyReport(
      days: dayStats,
      carbComplianceRate: compliance,
      glucoseCount: rangeGlucose.length,
      glucoseAverage: average,
      glucoseMin: minValue,
      glucoseMax: maxValue,
      problemMeals: problems,
      dailyBudgetGrams: dailyBudgetGrams,
    );
  }
}
