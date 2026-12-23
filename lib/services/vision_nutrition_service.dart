import 'dart:typed_data';

import '../core/constants/app_constants.dart';
import '../models/app_settings.dart';
import '../models/meal_models.dart';
import 'secure_store.dart';
import 'server_vision_service.dart';

/// 视觉营养估算服务的统一接口。
abstract class VisionNutritionService {
  /// 引擎标识（server / demo）。
  String get engineName;

  /// 是否为本地演示数据。
  bool get isDemo;

  /// 首次识别一餐。
  Future<AnalysisResult> analyze({
    required Uint8List imageBytes,
    required String mimeType,
    required MealType mealType,
    String? note,
  });

  /// 根据一句话补充/修正重新估算。
  Future<AnalysisResult> refine({
    required AnalysisResult previous,
    required String instruction,
    Uint8List? imageBytes,
    String? mimeType,
    required MealType mealType,
    String? note,
  });
}

/// 识别失败时抛出的异常，[message] 可直接展示给用户。
class VisionServiceException implements Exception {
  VisionServiceException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

/// 根据当前设置创建识别服务。
///
/// 产品开发规则①：大模型 token 统一走 ad3011 管理后台网关，客户端不再
/// 直连任何模型厂商、不再让用户自填模型 API Key。真实识别一律经拍卡记
/// 服务器（snapcal.workbao.net）转发到 ad3011 网关；演示模式为本地示例
/// 数据，不调用模型、不消耗 token。
VisionNutritionService buildVisionService(
  AppSettings settings, {
  SecureStore? secureStore,
}) {
  switch (settings.engine) {
    case RecognitionEngine.server:
      return ServerVisionService(
        client: SnapCalServerClient(secureStore: secureStore),
      );
    case RecognitionEngine.demo:
      return DemoVisionNutritionService();
  }
}

// ---------------------------------------------------------------------------
// 本地演示模式（无需 Key，完整走通 UI 流程，明确标记为演示数据）
// ---------------------------------------------------------------------------

class DemoVisionNutritionService implements VisionNutritionService {
  @override
  String get engineName => 'demo';

  @override
  bool get isDemo => true;

  @override
  Future<AnalysisResult> analyze({
    required Uint8List imageBytes,
    required String mimeType,
    required MealType mealType,
    String? note,
  }) async {
    await Future<void>.delayed(AppConstants.demoDelay);
    final combinedNote = (note ?? '').trim();
    final seed = (imageBytes.length + combinedNote.length * 7) & 0x7fffffff;
    final jitter = 0.96 + (seed % 9) / 100; // 0.96 – 1.04，保证每次略有差异
    final base =
        _baseItems(mealType).map((item) => item.scaled(jitter)).toList();
    final adjusted = _applyNoteAdjustments(base, combinedNote);
    final totals = MacroTotals.fromItems(adjusted);

    return AnalysisResult(
      items: List<FoodItem>.unmodifiable(adjusted),
      confidence: roundTo(0.70 + (seed % 7) / 100, 2),
      healthTip: _healthTip(mealType, combinedNote, totals),
      note: '演示模式：这是一份内置示例估算，未调用真实视觉模型。',
      isDemo: true,
      engine: engineName,
    );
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
    await Future<void>.delayed(const Duration(milliseconds: 600));
    final trimmed = instruction.trim();
    final adjusted = _applyRefineInstruction(previous.items, trimmed);
    final totals = MacroTotals.fromItems(adjusted);

    return AnalysisResult(
      items: List<FoodItem>.unmodifiable(adjusted),
      confidence: previous.confidence,
      healthTip: _healthTip(mealType, trimmed, totals),
      note: '演示模式：已按「$trimmed」调整示例数据（未调用真实模型）。',
      isDemo: true,
      engine: engineName,
    );
  }

  // ---- 演示数据模板 ----

  List<FoodItem> _baseItems(MealType mealType) {
    switch (mealType) {
      case MealType.breakfast:
        return <FoodItem>[
          _item('全麦面包 2 片', 70, 180, 7, 32, 3, 0.82),
          _item('煎蛋 1 个', 55, 95, 6.5, 0.5, 7, 0.84),
          _item('无糖豆浆 1 杯', 250, 80, 8, 8, 3.5, 0.8),
        ];
      case MealType.lunch:
        return <FoodItem>[
          _item('米饭 1 碗', 150, 174, 3.9, 38.7, 0.4, 0.86),
          _item('番茄炒蛋', 180, 215, 11, 10, 14.5, 0.78),
          _item('清炒西兰花', 150, 105, 6, 9, 5, 0.76),
          _item('烹调油（估算）', 12, 108, 0, 0, 12, 0.6, estimated: true),
        ];
      case MealType.dinner:
        return <FoodItem>[
          _item('杂粮饭 1 小碗', 120, 140, 4, 30, 0.8, 0.82),
          _item('清蒸鲈鱼', 150, 190, 30, 1, 7, 0.8),
          _item('蒜蓉菠菜', 150, 95, 5, 7, 5, 0.76),
          _item('烹调油（估算）', 8, 72, 0, 0, 8, 0.6, estimated: true),
        ];
      case MealType.snack:
        return <FoodItem>[
          _item('苹果 1 个', 180, 95, 0.5, 25, 0.3, 0.86),
          _item('无糖酸奶 1 杯', 150, 90, 5, 7, 4.5, 0.82),
          _item('混合坚果 1 小把', 15, 90, 2.5, 3, 8, 0.72),
        ];
    }
  }

  FoodItem _item(
    String name,
    double grams,
    double calories,
    double protein,
    double carbs,
    double fat,
    double confidence, {
    bool estimated = false,
  }) {
    return FoodItem(
      id: generateLocalId('demo'),
      name: name,
      portionGrams: grams,
      calories: calories,
      protein: protein,
      carbs: carbs,
      fat: fat,
      confidence: confidence,
      estimated: estimated,
    );
  }

  bool _isOil(FoodItem item) => item.estimated || item.name.contains('油');

  bool _isRice(FoodItem item) =>
      item.name.contains('米饭') ||
      item.name.contains('杂粮饭') ||
      item.name.contains('白饭');

  bool _isVegetable(FoodItem item) =>
      item.name.contains('菜') ||
      item.name.contains('西兰花') ||
      item.name.contains('菠菜');

  List<FoodItem> _applyNoteAdjustments(
    List<FoodItem> input,
    String note,
  ) {
    var items = List<FoodItem>.from(input);
    if (note.isEmpty) return items;

    // 「只吃一半」：整餐减半。
    if (note.contains('只吃一半') ||
        (note.contains('吃一半') && !note.contains('米饭'))) {
      items = items.map((item) => item.scaled(0.5)).toList();
    } else if (note.contains('米饭减半') || note.contains('饭减半')) {
      items =
          items.map((item) => _isRice(item) ? item.scaled(0.5) : item).toList();
    }

    // 少油 / 清淡：降低或去掉烹调油。
    if (note.contains('少油') || note.contains('清淡') || note.contains('水煮')) {
      items = items
          .map((item) => _isOil(item) ? item.scaled(0.25) : item)
          .where((item) => !_isOil(item) || item.calories >= 10)
          .toList();
    }
    if (note.contains('水煮') || note.contains('清蒸')) {
      items = items.where((item) => !_isOil(item)).toList();
    }

    // 外食重油：补一份估算油或提高油量。
    if (note.contains('重油') || note.contains('多油')) {
      final hasOil = items.any(_isOil);
      if (hasOil) {
        items = items
            .map((item) => _isOil(item) ? item.scaled(1.4) : item)
            .toList();
      } else {
        items.add(_item('烹调油（估算）', 15, 135, 0, 0, 15, 0.55, estimated: true));
      }
    }

    // 多加蔬菜。
    if (note.contains('多蔬菜') || note.contains('多加蔬菜') || note.contains('加蔬菜')) {
      final hasVeg = items.any(_isVegetable);
      if (hasVeg) {
        items = items
            .map((item) => _isVegetable(item) ? item.scaled(1.3) : item)
            .toList();
      } else {
        items.add(_item('白灼时蔬', 150, 60, 3, 6, 2.5, 0.75));
      }
    }

    // 高蛋白：补一份鸡胸肉。
    if (note.contains('高蛋白') || note.contains('加蛋白')) {
      final hasProtein = items.any(
        (item) => item.protein >= 20 || item.name.contains('鸡胸'),
      );
      if (!hasProtein) {
        items.add(_item('鸡胸肉（估算）', 100, 165, 31, 0, 3.6, 0.7));
      }
    }

    return items;
  }

  List<FoodItem> _applyRefineInstruction(
    List<FoodItem> input,
    String instruction,
  ) {
    var items = List<FoodItem>.from(input);
    if (instruction.isEmpty) return items;

    // 1) 去掉某道菜：「不要米饭」「去掉煎蛋」。
    final removeMatch =
        RegExp(r'(?:不要|去掉|不吃|没吃|去除)\s*([\u4e00-\u9fa5A-Za-z0-9]+)')
            .firstMatch(instruction);
    if (removeMatch != null) {
      final target = removeMatch.group(1) ?? '';
      final before = items.length;
      items = items.where((item) {
        if (target.isEmpty) return true;
        if (item.name.contains(target) || target.contains(item.name)) {
          return false;
        }
        // 处理「不要米饭」与「米饭 1 碗」这类前缀匹配。
        final firstTwo =
            item.name.length >= 2 ? item.name.substring(0, 2) : item.name;
        return !target.startsWith(firstTwo) || firstTwo.isEmpty;
      }).toList();
      // 没有匹配到具体菜名时忽略「不要X」本身，继续执行后续指令（如少油/减半）。
      if (items.length == before) {
        // 保持原列表，往下走。
      }
    }

    // 2) 份量调整。
    final wantsHalf = instruction.contains('一半') || instruction.contains('减半');
    final wantsDouble = instruction.contains('双份') ||
        instruction.contains('两倍') ||
        instruction.contains('加倍');
    if (wantsHalf) {
      final riceRelated =
          instruction.contains('饭') || instruction.contains('主食');
      if (riceRelated && !instruction.contains('只吃一半')) {
        items = items
            .map((item) => _isRice(item) ? item.scaled(0.5) : item)
            .toList();
      } else {
        items = items.map((item) => item.scaled(0.5)).toList();
      }
    } else if (wantsDouble) {
      items = items.map((item) => item.scaled(2.0)).toList();
    }

    // 3) 少油 / 水煮。
    if (instruction.contains('少油') ||
        instruction.contains('不要油') ||
        instruction.contains('不放油') ||
        instruction.contains('清淡') ||
        instruction.contains('水煮')) {
      items = items
          .map((item) => _isOil(item) ? item.scaled(0.25) : item)
          .where((item) => !_isOil(item) || item.calories >= 10)
          .toList();
    }
    if (instruction.contains('水煮') || instruction.contains('清蒸')) {
      items = items.where((item) => !_isOil(item)).toList();
    }

    // 4) 加菜。
    if (instruction.contains('加') && (instruction.contains('蛋'))) {
      items.add(_item('煎蛋 1 个', 55, 95, 6.5, 0.5, 7, 0.75));
    } else if (instruction.contains('加') &&
        (instruction.contains('蔬菜') || instruction.contains('青菜'))) {
      items.add(_item('白灼时蔬', 150, 60, 3, 6, 2.5, 0.75));
    }

    return items;
  }

  String _healthTip(MealType mealType, String note, MacroTotals totals) {
    final oilGrams = totals.fat;
    if (oilGrams >= 25) {
      return '这餐油脂偏高，下一餐试试清蒸或水煮更轻盈。';
    }
    if (totals.protein >= 30) {
      return '蛋白质很充足，再搭配一份蔬菜更均衡。';
    }
    if (totals.carbs >= 80) {
      return '主食占比偏高，可以增加一份蔬菜或优质蛋白。';
    }
    if (note.contains('少油')) {
      return '少油的选择很棒，注意搭配蛋白质和蔬菜。';
    }
    switch (mealType) {
      case MealType.breakfast:
        return '早餐搭配不错，记得再补一份水果或蔬菜。';
      case MealType.lunch:
        return '午餐七分饱，下午不容易犯困，饭后走走更好。';
      case MealType.dinner:
        return '晚餐尽量清淡，睡前三小时吃完更舒服。';
      case MealType.snack:
        return '加餐选坚果或酸奶，比甜食更耐饿。';
    }
  }
}
