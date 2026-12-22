import 'dart:convert';

/// 视觉识餐 Prompt 与 JSON 提取工具。
class NutritionPrompts {
  NutritionPrompts._();

  /// 供 Gemini / OpenAI / Edge Function 共用的 JSON 输出结构说明。
  static const String jsonSchema = r'''{
  "items": [
    {
      "name": "菜品或食物名称",
      "portion_grams": 150,
      "calories": 280,
      "protein": 12.5,
      "carbs": 8.0,
      "fat": 22.0,
      "confidence": 0.8
    }
  ],
  "total_calories": 280,
  "total_protein": 12.5,
  "total_carbs": 8.0,
  "total_fat": 22.0,
  "confidence": 0.8,
  "health_tip": "一句不超过 30 个汉字的健康建议",
  "note": "可选：一句话说明估算中最不确定的地方"
}''';

  static const String _rules = '''
请严格遵守以下规则：
1. 只输出一个合法的 JSON 对象，不要输出 Markdown 代码块、注释或任何额外文字。
2. 先识别画面中可见的主食、菜肴、饮品等；按「一道菜一项」拆分 items，不要把整餐合成一项，也不要把同一道菜拆得过碎。
3. 中餐和外卖常有隐形烹调油：若菜品明显经过煎、炒、炸、红烧，即使看不到油，也要估算烹调油，并作为独立一项输出（name 为「烹调油（估算）」），除非用户说明「少油 / 清淡 / 水煮 / 清蒸」等。清蒸、水煮、凉拌类菜品不要额外加油。
4. 份量以克（g）为单位估算；用户补充文字（如「少油」「米饭减半」「只吃一半」「外食重油」）必须体现在估算结果里。
5. 热量与三大营养素需符合营养学常识（蛋白质、碳水约 4 kcal/g，脂肪约 9 kcal/g）；total_* 必须等于各 item 之和（四舍五入后误差不超过 1）。
6. confidence 为 0–1 的小数，表示对整体估算的把握；画面模糊、份量难判断或菜品复杂时应更低（例如 0.5–0.7）。
7. health_tip 是一句不超过 30 个汉字、具体可执行的健康建议，语气友好，不要做医疗诊断。
8. note 为可选字段，用一句话说明估算中最不确定的地方。
9. 所有数值字段必须是数字，不要带单位或百分号。''';

  /// 首次识餐 Prompt。
  static String buildAnalyzePrompt({
    required String mealTypeLabel,
    String? userNote,
  }) {
    final note = (userNote ?? '').trim();
    final noteLine = note.isEmpty ? '（无）' : note;
    return '你是一位严谨的营养师兼图像识别专家。请根据这张餐食照片，估算其中每道菜/每种食物的份量与营养素。\n\n'
        '【餐次】$mealTypeLabel\n'
        '【用户补充】$noteLine\n\n'
        '$_rules\n\n'
        '输出 JSON 结构（严格遵守字段名与层级）：\n'
        '$jsonSchema';
  }

  /// 带补充文字重新估算的 Prompt。
  static String buildRefinePrompt({
    required String mealTypeLabel,
    required Map<String, dynamic> previousResult,
    required String instruction,
    String? userNote,
  }) {
    final note = (userNote ?? '').trim();
    final previousJson =
        const JsonEncoder.withIndent('  ').convert(previousResult);
    return '你是一位严谨的营养师兼图像识别专家。你之前已经对这张餐食照片给出了一版估算，现在用户提出了新的要求或修正，请你重新估算。\n\n'
        '【餐次】$mealTypeLabel\n'
        '【用户最初的补充】${note.isEmpty ? '（无）' : note}\n'
        '【上一版估算 JSON】\n$previousJson\n'
        '【用户的新要求】${instruction.trim()}\n\n'
        '请在上一版的基础上，按用户的新要求调整菜品、份量或烹调方式，其余合理部分可以保留。\n'
        '无论是否有图片，都输出一份完整的新 JSON（结构与上一版相同）。\n\n'
        '$_rules\n\n'
        '输出 JSON 结构（严格遵守字段名与层级）：\n'
        '$jsonSchema';
  }

  /// 从模型返回文本中提取 JSON 对象：去掉 ```json 围栏，截取第一个 { 到最后一个 }。
  static String extractJsonObject(String rawText) {
    var text = rawText.trim();
    if (text.isEmpty) return text;

    final fenceRegExp = RegExp(r'```(?:json|JSON)?\s*([\s\S]*?)\s*```');
    for (final match in fenceRegExp.allMatches(text)) {
      final inner = (match.group(1) ?? '').trim();
      if (inner.contains('{')) {
        text = inner;
        break;
      }
    }

    final start = text.indexOf('{');
    final end = text.lastIndexOf('}');
    if (start >= 0 && end > start) {
      return text.substring(start, end + 1).trim();
    }
    return text;
  }

  /// 提取并解析为 JSON 对象；失败时抛出 [FormatException]。
  static Map<String, dynamic> parseJsonObject(String rawText) {
    final cleaned = extractJsonObject(rawText);
    if (cleaned.isEmpty) {
      throw const FormatException('模型返回为空');
    }
    final dynamic decoded = jsonDecode(cleaned);
    if (decoded is Map<String, dynamic>) return decoded;
    if (decoded is Map) return Map<String, dynamic>.from(decoded);
    throw const FormatException('模型返回的 JSON 不是对象');
  }
}
