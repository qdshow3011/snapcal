import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:snapcal/app.dart';
import 'package:snapcal/core/constants/app_constants.dart';
import 'package:snapcal/features/result/meal_result_screen.dart';
import 'package:snapcal/models/meal_models.dart';
import 'package:snapcal/providers.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('snapcal_widget_test_');
    // 测试环境没有原生插件，用临时目录模拟 path_provider 的返回。
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async => tempDir.path,
    );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {
      // 忽略清理失败。
    }
  });

  testWidgets('主界面与三个 Tab 可以正常渲染', (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final SharedPreferences prefs = await SharedPreferences.getInstance();

    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          sharedPreferencesProvider.overrideWithValue(prefs),
        ],
        child: const SnapCalApp(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('拍卡记'), findsOneWidget);
    expect(find.text('三大营养素'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('今天还没有记录'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('今天还没有记录'), findsOneWidget);

    // 历史 Tab
    await tester.tap(find.byIcon(Icons.bar_chart_outlined));
    await tester.pumpAndSettle();
    expect(find.text('近 7 天趋势'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('按日记录'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('按日记录'), findsOneWidget);

    // 设置 Tab
    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pumpAndSettle();
    expect(find.text('个人目标与 TDEE'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('识别引擎'),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('识别引擎'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('本地数据'),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('本地数据'), findsOneWidget);

    // 回到今日并打开拍照页
    await tester.tap(find.byIcon(Icons.today_outlined));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('拍照记一餐'));
    await tester.pumpAndSettle();
    expect(find.text('拍一张餐盘照片'), findsOneWidget);
    expect(find.text('开始识别'), findsOneWidget);
  });

  testWidgets('结果页：份量倍率缩放、演示标记与保存到今日', (
    WidgetTester tester,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final SharedPreferences prefs = await SharedPreferences.getInstance();

    const AnalysisResult result = AnalysisResult(
      items: <FoodItem>[
        FoodItem(
          id: 'i1',
          name: '米饭',
          portionGrams: 150,
          calories: 174,
          protein: 3.9,
          carbs: 38.7,
          fat: 0.4,
        ),
        FoodItem(
          id: 'i2',
          name: '煎蛋',
          portionGrams: 55,
          calories: 95,
          protein: 6.5,
          carbs: 0.5,
          fat: 7,
        ),
      ],
      confidence: 0.8,
      healthTip: '蛋白质充足，搭配蔬菜更均衡。',
      isDemo: true,
      engine: 'demo',
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          sharedPreferencesProvider.overrideWithValue(prefs),
        ],
        child: MaterialApp(
          home: Builder(
            builder: (BuildContext context) {
              return Scaffold(
                body: Center(
                  child: TextButton(
                    onPressed: () {
                      Navigator.of(context).push<bool>(
                        MaterialPageRoute<bool>(
                          builder: (BuildContext context) => MealResultScreen(
                            initialResult: result,
                            imageBytes: Uint8List(0),
                            imageMimeType: 'image/jpeg',
                            mealType: MealType.lunch,
                            note: '少油',
                            engineName: 'demo',
                          ),
                        ),
                      );
                    },
                    child: const Text('打开结果页'),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开结果页'));
    await tester.pumpAndSettle();

    expect(find.text('估算结果'), findsOneWidget);
    expect(find.text('演示数据'), findsOneWidget);
    expect(find.text('269'), findsOneWidget);
    expect(find.text('蛋白质充足，搭配蔬菜更均衡。'), findsOneWidget);

    // 切到 1.5x：174*1.5=261，95*1.5=142.5 → 143，合计 404。
    await tester.tap(find.text('1.5x'));
    await tester.pumpAndSettle();
    expect(find.text('404'), findsOneWidget);

    // 保存到今日（文件写入是真实 IO，用 runAsync 等待完成）
    await tester.runAsync(() async {
      await tester.tap(find.textContaining('保存到今日'));
      await Future<void>.delayed(const Duration(milliseconds: 400));
    });
    await tester.pumpAndSettle();

    expect(find.text('打开结果页'), findsOneWidget);
    final String? saved = prefs.getString(AppConstants.prefsEntriesKey);
    expect(saved, isNotNull);
    expect(saved, contains('米饭'));
    expect(saved, contains('"meal_type":"lunch"'));
    expect(saved, contains('"note":"少油"'));
    expect(tempDir.existsSync(), isTrue);
  });
}
