import 'dart:math' as math;

/// 四舍五入到指定小数位（默认 1 位）。
double roundTo(double value, [int digits = 1]) {
  if (value.isNaN || value.isInfinite) return 0;
  final factor = math.pow(10, digits).toDouble();
  return (value * factor).round() / factor;
}

/// 把任意 JSON 值安全地转换为 double，可限制范围。
double jsonToDouble(
  Object? value, {
  double fallback = 0,
  double? min,
  double? max,
}) {
  final parsed = jsonToDoubleOrNull(value);
  var result = parsed ?? fallback;
  if (result.isNaN || result.isInfinite) result = fallback;
  if (min != null && result < min) result = min;
  if (max != null && result > max) result = max;
  return result;
}

/// 把任意 JSON 值安全地转换为 double；无法解析时返回 null。
double? jsonToDoubleOrNull(Object? value) {
  if (value is num) return value.toDouble();
  if (value is String) {
    final cleaned = value
        .trim()
        .replaceAll(',', '')
        .replaceAll(RegExp(r'[^0-9eE+\-.]'), '');
    if (cleaned.isEmpty) return null;
    return double.tryParse(cleaned);
  }
  return null;
}

int jsonToInt(Object? value, {int fallback = 0, int? min, int? max}) {
  final parsed = jsonToDoubleOrNull(value);
  if (parsed == null || parsed.isNaN || parsed.isInfinite) return fallback;
  var result = parsed.round();
  if (min != null && result < min) result = min;
  if (max != null && result > max) result = max;
  return result;
}

String jsonToString(Object? value, {String fallback = ''}) {
  if (value == null) return fallback;
  if (value is String) {
    final trimmed = value.trim();
    return trimmed.isEmpty ? fallback : trimmed;
  }
  if (value is num || value is bool) return value.toString();
  return fallback;
}

bool jsonToBool(Object? value, {bool fallback = false}) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) {
    final lower = value.trim().toLowerCase();
    if (lower == 'true' || lower == '1' || lower == 'yes') return true;
    if (lower == 'false' || lower == '0' || lower == 'no') return false;
  }
  return fallback;
}

DateTime? jsonToDate(Object? value) {
  if (value == null) return null;
  if (value is DateTime) return value;
  if (value is int) {
    return DateTime.fromMillisecondsSinceEpoch(value).toLocal();
  }
  if (value is String) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return null;
    return DateTime.tryParse(trimmed)?.toLocal();
  }
  return null;
}

Object? _firstValue(Map<String, dynamic> json, List<String> keys) {
  for (final key in keys) {
    if (json.containsKey(key) && json[key] != null) return json[key];
  }
  return null;
}

double? _firstDoubleOrNull(
  Map<String, dynamic> json,
  List<String> keys,
) {
  for (final key in keys) {
    if (json.containsKey(key) && json[key] != null) {
      return jsonToDoubleOrNull(json[key]);
    }
  }
  return null;
}

double _firstDouble(
  Map<String, dynamic> json,
  List<String> keys, {
  double fallback = 0,
  double? min,
  double? max,
}) {
  for (final key in keys) {
    if (json.containsKey(key) && json[key] != null) {
      return jsonToDouble(json[key], fallback: fallback, min: min, max: max);
    }
  }
  return jsonToDouble(fallback, min: min, max: max);
}

String _firstString(
  Map<String, dynamic> json,
  List<String> keys, {
  String fallback = '',
}) {
  for (final key in keys) {
    if (json.containsKey(key) && json[key] != null) {
      final value = jsonToString(json[key], fallback: '');
      if (value.isNotEmpty) return value;
    }
  }
  return fallback;
}

/// 把 0–1 或 0–100 的置信度归一化到 0–1。
double normalizeConfidence(double value, {double fallback = 0.75}) {
  if (value.isNaN || value.isInfinite || value <= 0) return fallback;
  var normalized = value;
  if (normalized > 1 && normalized <= 100) normalized = normalized / 100;
  return normalized.clamp(0.0, 1.0).toDouble();
}

int _idCounter = 0;

/// 生成本地唯一 ID（不依赖额外包）。
String generateLocalId([String prefix = 'm']) {
  _idCounter++;
  final micros = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
  final random = math.Random().nextInt(0xFFFFFF).toRadixString(36);
  return '${prefix}_${micros}_${_idCounter.toRadixString(36)}$random';
}

/// 餐次类型。
enum MealType {
  breakfast('早餐', '🌅'),
  lunch('午餐', '☀️'),
  dinner('晚餐', '🌙'),
  snack('加餐', '🍎');

  const MealType(this.label, this.emoji);

  final String label;
  final String emoji;

  static const Map<String, MealType> _alias = <String, MealType>{
    'breakfast': MealType.breakfast,
    '早餐': MealType.breakfast,
    '早饭': MealType.breakfast,
    'lunch': MealType.lunch,
    '午餐': MealType.lunch,
    '午饭': MealType.lunch,
    '中饭': MealType.lunch,
    'dinner': MealType.dinner,
    '晚餐': MealType.dinner,
    '晚饭': MealType.dinner,
    'snack': MealType.snack,
    '加餐': MealType.snack,
    '小食': MealType.snack,
    '零食': MealType.snack,
  };

  /// 从存储值或模型文本中解析餐次，未知时回退到午餐。
  static MealType fromStorage(Object? value) {
    if (value == null) return MealType.lunch;
    final raw = value.toString().trim();
    return _alias[raw.toLowerCase()] ?? _alias[raw] ?? MealType.lunch;
  }

  /// 按当前时间推测餐次。
  static MealType forTime(DateTime time) {
    final hour = time.hour;
    if (hour >= 4 && hour < 10) return MealType.breakfast;
    if (hour >= 10 && hour < 15) return MealType.lunch;
    if (hour >= 15 && hour < 21) return MealType.dinner;
    return MealType.snack;
  }
}

/// 单个菜品 / 食物的估算结果。
class FoodItem {
  const FoodItem({
    required this.id,
    required this.name,
    required this.portionGrams,
    required this.calories,
    required this.protein,
    required this.carbs,
    required this.fat,
    this.confidence = 0.8,
    this.estimated = false,
  });

  final String id;
  final String name;
  final double portionGrams;
  final double calories;
  final double protein;
  final double carbs;
  final double fat;
  final double confidence;

  /// 是否为估算补充项（例如中餐烹调油）。
  final bool estimated;

  FoodItem copyWith({
    String? id,
    String? name,
    double? portionGrams,
    double? calories,
    double? protein,
    double? carbs,
    double? fat,
    double? confidence,
    bool? estimated,
  }) {
    return FoodItem(
      id: id ?? this.id,
      name: name ?? this.name,
      portionGrams: portionGrams ?? this.portionGrams,
      calories: calories ?? this.calories,
      protein: protein ?? this.protein,
      carbs: carbs ?? this.carbs,
      fat: fat ?? this.fat,
      confidence: confidence ?? this.confidence,
      estimated: estimated ?? this.estimated,
    );
  }

  /// 按倍率缩放份量与营养素（热量取整，克数保留 1 位小数）。
  FoodItem scaled(double factor) {
    final safe = factor <= 0 ? 1.0 : factor;
    return copyWith(
      portionGrams: roundTo(portionGrams * safe, 1),
      calories: roundTo(calories * safe, 0),
      protein: roundTo(protein * safe, 1),
      carbs: roundTo(carbs * safe, 1),
      fat: roundTo(fat * safe, 1),
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'name': name,
      'portion_grams': portionGrams,
      'calories': calories,
      'protein': protein,
      'carbs': carbs,
      'fat': fat,
      'confidence': confidence,
      if (estimated) 'estimated': true,
    };
  }

  /// 宽容解析：兼容 snake_case / camelCase、字符串数字、缺失或负数。
  factory FoodItem.fromJson(Map<String, dynamic> json, {String? fallbackId}) {
    final name = _firstString(
      json,
      const <String>['name', 'food', 'dish', 'title', '菜名'],
      fallback: '未命名食物',
    );
    final portionGrams = _firstDouble(
      json,
      const <String>[
        'portion_grams',
        'portionGrams',
        'grams',
        'weight_g',
        'weight'
      ],
      fallback: 0,
      min: 0,
      max: 5000,
    );
    final protein = _firstDouble(
      json,
      const <String>['protein', 'protein_g', 'proteinG', '蛋白质'],
      fallback: 0,
      min: 0,
      max: 1000,
    );
    final carbs = _firstDouble(
      json,
      const <String>['carbs', 'carbohydrates', 'carbs_g', 'carbsG', '碳水'],
      fallback: 0,
      min: 0,
      max: 1000,
    );
    final fat = _firstDouble(
      json,
      const <String>['fat', 'fat_g', 'fatG', '脂肪'],
      fallback: 0,
      min: 0,
      max: 1000,
    );
    final reportedCalories = _firstDoubleOrNull(
      json,
      const <String>['calories', 'kcal', 'energy', 'cal', '热量'],
    );
    var calories = reportedCalories ?? (protein * 4 + carbs * 4 + fat * 9);
    if (calories.isNaN || calories.isInfinite || calories < 0) calories = 0;
    if (calories > 10000) calories = 10000;

    final String itemId = _firstString(json, const <String>['id']);
    final double confidenceRaw = _firstDouble(
      json,
      const <String>['confidence', 'certainty', '置信度'],
      fallback: 0.8,
    );

    return FoodItem(
      id: itemId.isNotEmpty ? itemId : (fallbackId ?? generateLocalId('i')),
      name: name,
      portionGrams: portionGrams,
      calories: roundTo(calories, 0),
      protein: protein,
      carbs: carbs,
      fat: fat,
      confidence: normalizeConfidence(confidenceRaw, fallback: 0.8),
      estimated: jsonToBool(
        _firstValue(json, const <String>['estimated', 'is_estimated']),
      ),
    );
  }
}

/// 一餐或一日的营养素合计。
class MacroTotals {
  const MacroTotals({
    required this.calories,
    required this.protein,
    required this.carbs,
    required this.fat,
  });

  const MacroTotals.zero()
      : calories = 0,
        protein = 0,
        carbs = 0,
        fat = 0;

  final double calories;
  final double protein;
  final double carbs;
  final double fat;

  factory MacroTotals.fromItems(Iterable<FoodItem> items) {
    var calories = 0.0;
    var protein = 0.0;
    var carbs = 0.0;
    var fat = 0.0;
    for (final item in items) {
      calories += item.calories;
      protein += item.protein;
      carbs += item.carbs;
      fat += item.fat;
    }
    return MacroTotals(
      calories: roundTo(calories, 0),
      protein: roundTo(protein, 1),
      carbs: roundTo(carbs, 1),
      fat: roundTo(fat, 1),
    );
  }

  bool get isEmpty => calories <= 0 && protein <= 0 && carbs <= 0 && fat <= 0;

  MacroTotals operator +(MacroTotals other) {
    return MacroTotals(
      calories: roundTo(calories + other.calories, 0),
      protein: roundTo(protein + other.protein, 1),
      carbs: roundTo(carbs + other.carbs, 1),
      fat: roundTo(fat + other.fat, 1),
    );
  }

  MacroTotals scaled(double factor) {
    final safe = factor <= 0 ? 1.0 : factor;
    return MacroTotals(
      calories: roundTo(calories * safe, 0),
      protein: roundTo(protein * safe, 1),
      carbs: roundTo(carbs * safe, 1),
      fat: roundTo(fat * safe, 1),
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'calories': calories,
      'protein': protein,
      'carbs': carbs,
      'fat': fat,
    };
  }

  factory MacroTotals.fromJson(Map<String, dynamic> json) {
    return MacroTotals(
      calories: _firstDouble(
        json,
        const <String>[
          'total_calories',
          'totalCalories',
          'calories',
          'kcal',
        ],
        fallback: 0,
        min: 0,
      ),
      protein: _firstDouble(
        json,
        const <String>[
          'total_protein',
          'totalProtein',
          'protein',
          'protein_g',
        ],
        fallback: 0,
        min: 0,
      ),
      carbs: _firstDouble(
        json,
        const <String>[
          'total_carbs',
          'totalCarbs',
          'carbs',
          'carbohydrates',
          'carbs_g',
        ],
        fallback: 0,
        min: 0,
      ),
      fat: _firstDouble(
        json,
        const <String>['total_fat', 'totalFat', 'fat', 'fat_g'],
        fallback: 0,
        min: 0,
      ),
    );
  }
}

/// 每日营养目标。
class DailyTarget {
  const DailyTarget({
    required this.calories,
    required this.protein,
    required this.carbs,
    required this.fat,
  });

  static const DailyTarget defaults = DailyTarget(
    calories: 2000,
    protein: 120,
    carbs: 245,
    fat: 60,
  );

  final double calories;
  final double protein;
  final double carbs;
  final double fat;

  bool get isValid =>
      calories.isFinite &&
      calories >= 800 &&
      calories <= 10000 &&
      protein.isFinite &&
      protein >= 0 &&
      protein <= 1000 &&
      carbs.isFinite &&
      carbs >= 0 &&
      carbs <= 1000 &&
      fat.isFinite &&
      fat >= 0 &&
      fat <= 1000;

  DailyTarget copyWith({
    double? calories,
    double? protein,
    double? carbs,
    double? fat,
  }) {
    return DailyTarget(
      calories: calories ?? this.calories,
      protein: protein ?? this.protein,
      carbs: carbs ?? this.carbs,
      fat: fat ?? this.fat,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'calories': calories,
      'protein': protein,
      'carbs': carbs,
      'fat': fat,
    };
  }

  factory DailyTarget.fromJson(Map<String, dynamic> json) {
    final target = DailyTarget(
      calories: _firstDouble(
        json,
        const <String>['calories', 'target_calories', 'targetCalories'],
        fallback: defaults.calories,
        min: 0,
      ),
      protein: _firstDouble(
        json,
        const <String>['protein', 'target_protein', 'targetProtein'],
        fallback: defaults.protein,
        min: 0,
      ),
      carbs: _firstDouble(
        json,
        const <String>['carbs', 'target_carbs', 'targetCarbs'],
        fallback: defaults.carbs,
        min: 0,
      ),
      fat: _firstDouble(
        json,
        const <String>['fat', 'target_fat', 'targetFat'],
        fallback: defaults.fat,
        min: 0,
      ),
    );
    return target.isValid ? target : defaults;
  }
}

/// 性别（影响 BMR 计算）。
enum Gender {
  male('男'),
  female('女'),
  unspecified('未指定');

  const Gender(this.label);

  final String label;

  static Gender fromStorage(Object? value) {
    if (value == null) return Gender.unspecified;
    final raw = value.toString().trim().toLowerCase();
    for (final gender in Gender.values) {
      if (gender.name == raw || gender.label == value.toString().trim()) {
        return gender;
      }
    }
    return Gender.unspecified;
  }
}

/// 活动水平（TDEE 系数）。
enum ActivityLevel {
  sedentary(1.2, '久坐少动', '几乎不运动，办公室工作'),
  light(1.375, '轻度活动', '每周运动 1–3 天'),
  moderate(1.55, '中度活动', '每周运动 3–5 天'),
  active(1.725, '高度活动', '每周运动 6–7 天'),
  veryActive(1.9, '极高活动', '体力工作或每天高强度训练');

  const ActivityLevel(this.factor, this.label, this.description);

  final double factor;
  final String label;
  final String description;

  static ActivityLevel fromStorage(Object? value) {
    if (value == null) return ActivityLevel.light;
    final raw = value.toString().trim();
    final lower = raw.toLowerCase();
    final normalized = lower.replaceAll('-', '_').replaceAll(' ', '_');
    for (final level in ActivityLevel.values) {
      if (level.name.toLowerCase() == normalized ||
          level.label == raw ||
          level.name.toLowerCase() == lower) {
        return level;
      }
    }
    return ActivityLevel.light;
  }
}

/// 健身目标。
enum FitnessGoal {
  lose('减脂', '每日约 20% 热量缺口'),
  maintain('维持', '保持当前体重'),
  gain('增肌', '每日约 10% 热量盈余');

  const FitnessGoal(this.label, this.description);

  final String label;
  final String description;

  static FitnessGoal fromStorage(Object? value) {
    if (value == null) return FitnessGoal.maintain;
    final raw = value.toString().trim();
    for (final goal in FitnessGoal.values) {
      if (goal.name == raw.toLowerCase() || goal.label == raw) return goal;
    }
    return FitnessGoal.maintain;
  }
}

/// 糖尿病类型（糖尿病管理模式）。
enum DiabetesType {
  type1('1型'),
  type2('2型'),
  gestational('妊娠期'),
  prediabetes('糖尿病前期');

  const DiabetesType(this.label);

  final String label;

  static DiabetesType fromStorage(Object? value) {
    if (value == null) return DiabetesType.type2;
    final raw = value.toString().trim();
    for (final type in DiabetesType.values) {
      if (type.name == raw.toLowerCase() || type.label == raw) return type;
    }
    switch (raw.toLowerCase()) {
      case 'type_1':
      case 't1':
        return DiabetesType.type1;
      case 'type_2':
      case 't2':
        return DiabetesType.type2;
      case 'gdm':
        return DiabetesType.gestational;
      case 'pre_diabetes':
      case 'pre':
        return DiabetesType.prediabetes;
    }
    return DiabetesType.type2;
  }
}

/// 用户身体信息（用于 BMR / TDEE 与目标推荐）。
class UserProfile {
  const UserProfile({
    this.gender = Gender.unspecified,
    this.age = 30,
    this.heightCm = 170,
    this.weightKg = 65,
    this.activityLevel = ActivityLevel.light,
    this.goal = FitnessGoal.maintain,
    this.diabetesEnabled = false,
    this.diabetesType = DiabetesType.type2,
  });

  final Gender gender;
  final int age;
  final double heightCm;
  final double weightKg;
  final ActivityLevel activityLevel;
  final FitnessGoal goal;

  /// 糖尿病管理模式开关与类型。
  final bool diabetesEnabled;
  final DiabetesType diabetesType;

  UserProfile copyWith({
    Gender? gender,
    int? age,
    double? heightCm,
    double? weightKg,
    ActivityLevel? activityLevel,
    FitnessGoal? goal,
    bool? diabetesEnabled,
    DiabetesType? diabetesType,
  }) {
    return UserProfile(
      gender: gender ?? this.gender,
      age: age ?? this.age,
      heightCm: heightCm ?? this.heightCm,
      weightKg: weightKg ?? this.weightKg,
      activityLevel: activityLevel ?? this.activityLevel,
      goal: goal ?? this.goal,
      diabetesEnabled: diabetesEnabled ?? this.diabetesEnabled,
      diabetesType: diabetesType ?? this.diabetesType,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'gender': gender.name,
      'age': age,
      'height_cm': heightCm,
      'weight_kg': weightKg,
      'activity_level': activityLevel.name,
      'goal': goal.name,
      'diabetes_enabled': diabetesEnabled,
      'diabetes_type': diabetesType.name,
    };
  }

  factory UserProfile.fromJson(Map<String, dynamic> json) {
    return UserProfile(
      gender: Gender.fromStorage(_firstValue(json, const <String>['gender'])),
      age: jsonToInt(
        _firstValue(json, const <String>['age']),
        fallback: 30,
        min: 10,
        max: 120,
      ),
      heightCm: _firstDouble(
        json,
        const <String>['height_cm', 'heightCm', 'height'],
        fallback: 170,
        min: 100,
        max: 250,
      ),
      weightKg: _firstDouble(
        json,
        const <String>['weight_kg', 'weightKg', 'weight'],
        fallback: 65,
        min: 25,
        max: 300,
      ),
      activityLevel: ActivityLevel.fromStorage(
        _firstValue(json, const <String>['activity_level', 'activityLevel']),
      ),
      goal: FitnessGoal.fromStorage(_firstValue(json, const <String>['goal'])),
      diabetesEnabled: jsonToBool(
        _firstValue(
            json, const <String>['diabetes_enabled', 'diabetesEnabled']),
      ),
      diabetesType: DiabetesType.fromStorage(
        _firstValue(json, const <String>['diabetes_type', 'diabetesType']),
      ),
    );
  }
}

/// 一次 AI 识餐的结果。
class AnalysisResult {
  const AnalysisResult({
    required this.items,
    required this.confidence,
    required this.healthTip,
    this.note = '',
    this.isDemo = false,
    this.engine = '',
  });

  final List<FoodItem> items;

  /// 整体置信度 0–1。
  final double confidence;

  /// 一句简短健康建议。
  final String healthTip;

  /// 模型对不确定性的补充说明。
  final String note;

  /// 是否为本地演示数据。
  final bool isDemo;

  /// 识别引擎名称（demo / gemini / openai / supabase-proxy）。
  final String engine;

  MacroTotals get totals => MacroTotals.fromItems(items);

  AnalysisResult copyWith({
    List<FoodItem>? items,
    double? confidence,
    String? healthTip,
    String? note,
    bool? isDemo,
    String? engine,
  }) {
    return AnalysisResult(
      items: items ?? this.items,
      confidence: confidence ?? this.confidence,
      healthTip: healthTip ?? this.healthTip,
      note: note ?? this.note,
      isDemo: isDemo ?? this.isDemo,
      engine: engine ?? this.engine,
    );
  }

  /// 对全部菜品按倍率缩放。
  AnalysisResult scaled(double factor) {
    return copyWith(
      items: items.map((item) => item.scaled(factor)).toList(growable: false),
    );
  }

  /// 解析模型返回的 JSON（兼容 snake_case 与 camelCase）。
  ///
  /// 合计以分项之和为准；若模型给出的 total_* 与分项之和偏差超过 15%，
  /// 会自动下调置信度并在 note 中说明。
  factory AnalysisResult.fromJson(
    Map<String, dynamic> json, {
    bool isDemo = false,
    String engine = '',
  }) {
    final rawItems =
        _firstValue(json, const <String>['items', 'foods', 'dishes']);
    final items = <FoodItem>[];
    if (rawItems is List) {
      for (var i = 0; i < rawItems.length; i++) {
        final raw = rawItems[i];
        if (raw is Map) {
          items.add(
            FoodItem.fromJson(
              Map<String, dynamic>.from(raw),
              fallbackId: 'item_${i + 1}',
            ),
          );
        }
      }
    }

    final reported = MacroTotals.fromJson(json);
    var note = _firstString(
        json, const <String>['note', 'remark', 'uncertainty', '说明']);

    if (items.isEmpty) {
      if (reported.isEmpty) {
        throw const FormatException('模型返回中没有可用的菜品数据');
      }
      items.add(
        FoodItem(
          id: 'item_summary',
          name: '综合估算',
          portionGrams: _firstDouble(
            json,
            const <String>['total_grams', 'totalGrams', 'portion_grams'],
            fallback: 0,
            min: 0,
          ),
          calories: reported.calories,
          protein: reported.protein,
          carbs: reported.carbs,
          fat: reported.fat,
          confidence: normalizeConfidence(
            _firstDouble(json, const <String>['confidence'], fallback: 0.6),
            fallback: 0.6,
          ),
          estimated: true,
        ),
      );
    }

    var confidence = normalizeConfidence(
      _firstDouble(json, const <String>['confidence', 'overall_confidence'],
          fallback: 0.75),
    );

    final deviation = _deviationBetween(MacroTotals.fromItems(items), reported);
    if (deviation > 0.15) {
      confidence = roundTo(confidence * 0.85, 2);
      if (note.isEmpty) {
        note = '模型给出的合计与分项之和不一致，已按分项重新汇总。';
      }
    }

    return AnalysisResult(
      items: List<FoodItem>.unmodifiable(items),
      confidence: confidence,
      healthTip: _firstString(
        json,
        const <String>['health_tip', 'healthTip', 'tip', 'advice', '建议'],
      ),
      note: note,
      isDemo: isDemo ||
          jsonToBool(_firstValue(json, const <String>['is_demo', 'isDemo'])),
      engine: engine.isNotEmpty
          ? engine
          : _firstString(json, const <String>['engine', 'source']),
    );
  }

  /// 模型给出的合计与当前分项之和的最大相对偏差（0 表示一致）。
  double reportedTotalsDeviation(Map<String, dynamic> raw) {
    return _deviationBetween(totals, MacroTotals.fromJson(raw));
  }

  static double _deviationBetween(MacroTotals computed, MacroTotals reported) {
    if (reported.isEmpty) return 0;
    double relative(double a, double b) {
      if (b.abs() < 0.001) return 0;
      return (a - b).abs() / b.abs();
    }

    return math.max(
      math.max(
        relative(computed.calories, reported.calories),
        relative(computed.protein, reported.protein),
      ),
      math.max(
        relative(computed.carbs, reported.carbs),
        relative(computed.fat, reported.fat),
      ),
    );
  }

  Map<String, dynamic> toJson() {
    final total = totals;
    return <String, dynamic>{
      'items': items.map((item) => item.toJson()).toList(growable: false),
      'total_calories': total.calories,
      'total_protein': total.protein,
      'total_carbs': total.carbs,
      'total_fat': total.fat,
      'confidence': confidence,
      'health_tip': healthTip,
      'note': note,
      'engine': engine,
      'is_demo': isDemo,
    };
  }
}

/// 一条已保存的用餐记录。
class MealEntry {
  const MealEntry({
    required this.id,
    required this.createdAt,
    required this.mealType,
    required this.items,
    this.note = '',
    this.confidence = 0.75,
    this.healthTip = '',
    this.isDemo = false,
    this.engine = '',
    this.imagePath,
    DateTime? updatedAt,
    this.deleted = false,
  }) : updatedAt = updatedAt ?? createdAt;

  final String id;
  final DateTime createdAt;

  /// 最后修改时间（同步合并后写胜出依据）。
  final DateTime updatedAt;

  /// 删除墓碑：true 表示已删除，同步时传播删除，界面不展示。
  final bool deleted;
  final MealType mealType;
  final List<FoodItem> items;
  final String note;
  final double confidence;
  final String healthTip;
  final bool isDemo;
  final String engine;
  final String? imagePath;

  MacroTotals get totals => MacroTotals.fromItems(items);

  String get summaryTitle {
    if (items.isEmpty) return '未命名记录';
    final names = items.take(2).map((item) => item.name).toList();
    if (items.length <= 2) return names.join('、');
    return '${names.join('、')} 等 ${items.length} 项';
  }

  MealEntry copyWith({
    String? id,
    DateTime? createdAt,
    MealType? mealType,
    List<FoodItem>? items,
    String? note,
    double? confidence,
    String? healthTip,
    bool? isDemo,
    String? engine,
    String? imagePath,
    DateTime? updatedAt,
    bool? deleted,
  }) {
    return MealEntry(
      id: id ?? this.id,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      deleted: deleted ?? this.deleted,
      mealType: mealType ?? this.mealType,
      items: items ?? this.items,
      note: note ?? this.note,
      confidence: confidence ?? this.confidence,
      healthTip: healthTip ?? this.healthTip,
      isDemo: isDemo ?? this.isDemo,
      engine: engine ?? this.engine,
      imagePath: imagePath ?? this.imagePath,
    );
  }

  /// 把 AI 识别结果转为本地记录。
  factory MealEntry.fromAnalysis({
    required AnalysisResult result,
    required MealType mealType,
    String? note,
    String? imagePath,
    DateTime? createdAt,
    String? id,
  }) {
    return MealEntry(
      id: id ?? generateLocalId('m'),
      createdAt: createdAt ?? DateTime.now(),
      mealType: mealType,
      items: List<FoodItem>.unmodifiable(result.items),
      note: note ?? '',
      confidence: result.confidence,
      healthTip: result.healthTip,
      isDemo: result.isDemo,
      engine: result.engine,
      imagePath: imagePath,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'created_at': createdAt.toIso8601String(),
      'updated_at': updatedAt.toIso8601String(),
      'deleted': deleted,
      'meal_type': mealType.name,
      'note': note,
      'confidence': confidence,
      'health_tip': healthTip,
      'is_demo': isDemo,
      'engine': engine,
      if (imagePath != null && imagePath!.isNotEmpty) 'image_path': imagePath,
      'items': items.map((item) => item.toJson()).toList(growable: false),
    };
  }

  /// 宽容解析本地记录，损坏的字段会回退到安全默认值。
  factory MealEntry.fromJson(Map<String, dynamic> json) {
    final id = _firstString(json, const <String>['id'],
        fallback: generateLocalId('m'));
    final items = <FoodItem>[];
    final rawItems = _firstValue(json, const <String>['items', 'foods']);
    if (rawItems is List) {
      for (var i = 0; i < rawItems.length; i++) {
        final raw = rawItems[i];
        if (raw is Map) {
          items.add(
            FoodItem.fromJson(
              Map<String, dynamic>.from(raw),
              fallbackId: '${id}_item_${i + 1}',
            ),
          );
        }
      }
    }
    if (items.isEmpty) {
      final reported = MacroTotals.fromJson(json);
      if (!reported.isEmpty) {
        items.add(
          FoodItem(
            id: '${id}_summary',
            name: '综合估算',
            portionGrams: 0,
            calories: reported.calories,
            protein: reported.protein,
            carbs: reported.carbs,
            fat: reported.fat,
            confidence: normalizeConfidence(
              _firstDouble(json, const <String>['confidence'], fallback: 0.6),
              fallback: 0.6,
            ),
            estimated: true,
          ),
        );
      }
    }

    final DateTime createdAt = jsonToDate(
          _firstValue(
            json,
            const <String>[
              'created_at',
              'createdAt',
              'eaten_at',
              'eatenAt',
              'timestamp',
            ],
          ),
        ) ??
        DateTime.now();
    return MealEntry(
      id: id,
      createdAt: createdAt,
      updatedAt: jsonToDate(
            _firstValue(json, const <String>['updated_at', 'updatedAt']),
          ) ??
          createdAt,
      deleted: jsonToBool(_firstValue(json, const <String>['deleted'])),
      mealType: MealType.fromStorage(
        _firstValue(json, const <String>['meal_type', 'mealType', 'type']),
      ),
      items: List<FoodItem>.unmodifiable(items),
      note: _firstString(json, const <String>['note', 'remark']),
      confidence: normalizeConfidence(
        _firstDouble(json, const <String>['confidence'], fallback: 0.75),
      ),
      healthTip:
          _firstString(json, const <String>['health_tip', 'healthTip', 'tip']),
      isDemo:
          jsonToBool(_firstValue(json, const <String>['is_demo', 'isDemo'])),
      engine: _firstString(json, const <String>['engine', 'source']),
      imagePath:
          _firstString(json, const <String>['image_path', 'imagePath']).isEmpty
              ? null
              : _firstString(json, const <String>['image_path', 'imagePath']),
    );
  }
}
