import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/date_utils.dart';
import '../../core/utils/nutrition_calc.dart';
import '../../models/diabetes_models.dart';
import '../../models/meal_models.dart';
import '../../providers.dart';
import '../widgets/entry_widgets.dart';

/// 历史页：近 7 天热量/蛋白质柱状图 + 按日回看列表。
class HistoryScreen extends ConsumerStatefulWidget {
  const HistoryScreen({super.key});

  @override
  ConsumerState<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends ConsumerState<HistoryScreen> {
  /// `calories` 或 `protein`。
  String _metric = 'calories';

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final DateTime today = dateOnly(DateTime.now());
    final List<DateTime> days = recentDays(today, count: 7);
    final DailyTarget target = ref.watch(
      settingsProvider.select((settings) => settings.dailyTarget),
    );
    // 监听记录变化，确保下面的汇总随之刷新。
    ref.watch(entriesProvider);
    final List<MacroTotals> totalsByDay =
        days.map((DateTime day) => ref.watch(dayTotalsProvider(day))).toList();

    final bool isCalories = _metric == 'calories';
    final List<double> values = totalsByDay
        .map((MacroTotals totals) =>
            isCalories ? totals.calories : totals.protein)
        .toList();
    final double targetValue = isCalories ? target.calories : target.protein;
    // 日均按有记录（非演示）天数平均，排除无记录日，避免被 0 拉低。
    final List<List<MealEntry>> entriesByDay = days
        .map((DateTime day) => ref.watch(entriesForDayProvider(day)))
        .toList();
    final List<double> recordedValues = <double>[
      for (var i = 0; i < days.length; i++)
        if (entriesByDay[i].any((MealEntry entry) => !entry.isDemo)) values[i],
    ];
    final double average = recordedValues.isEmpty
        ? 0
        : recordedValues.reduce((double a, double b) => a + b) /
            recordedValues.length;
    final List<String> labels = days
        .map(
          (DateTime day) => isSameDay(day, today) ? '今天' : weekdayLabel(day),
        )
        .toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('历史'),
        actions: <Widget>[
          Padding(
            padding: const EdgeInsets.only(right: 16),
            child: Center(
              child: Text(
                '近 7 天',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 130),
        children: <Widget>[
          SectionCard(
            title: '近 7 天趋势',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<String>(
                    showSelectedIcon: false,
                    segments: const <ButtonSegment<String>>[
                      ButtonSegment<String>(
                        value: 'calories',
                        label: Text('热量 (kcal)'),
                        icon: Icon(Icons.local_fire_department_outlined),
                      ),
                      ButtonSegment<String>(
                        value: 'protein',
                        label: Text('蛋白质 (g)'),
                        icon: Icon(Icons.fitness_center_rounded),
                      ),
                    ],
                    selected: <String>{_metric},
                    onSelectionChanged: (Set<String> selection) {
                      setState(() => _metric = selection.first);
                    },
                  ),
                ),
                const SizedBox(height: 16),
                SizedBox(
                  height: 216,
                  width: double.infinity,
                  child: CustomPaint(
                    painter: SevenDayBarPainter(
                      values: values,
                      labels: labels,
                      target: targetValue,
                      barColor:
                          isCalories ? AppColors.calories : AppColors.protein,
                      textColor: scheme.onSurface,
                      secondaryTextColor: scheme.onSurfaceVariant,
                      gridColor: scheme.outlineVariant.withValues(alpha: 0.45),
                      highlightIndex: days.length - 1,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: <Widget>[
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color:
                            isCalories ? AppColors.calories : AppColors.protein,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                    const SizedBox(width: 5),
                    Text(
                      '每日摄入',
                      style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Container(
                      width: 14,
                      height: 2,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
                    ),
                    const SizedBox(width: 5),
                    Text(
                      '目标 ${NutritionCalc.formatNumber(targetValue)}',
                      style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      '有记录日均 ${NutritionCalc.formatNumber(average)}'
                      '${isCalories ? ' kcal' : ' g'}',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          Text(
            '按日记录',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 10),
          for (final DateTime day in days.reversed)
            _DayHistoryCard(day: day, today: today),
          const SizedBox(height: 8),
          Text(
            AppConstants.disclaimer,
            style: TextStyle(
              fontSize: 11.5,
              height: 1.5,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _DayHistoryCard extends ConsumerWidget {
  const _DayHistoryCard({required this.day, required this.today});

  final DateTime day;
  final DateTime today;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final List<MealEntry> entries = ref.watch(entriesForDayProvider(day));
    final MacroTotals totals = ref.watch(dayTotalsProvider(day));
    final bool isToday = isSameDay(day, today);
    final String title = isToday
        ? '今天 · ${formatDateWithWeekday(day)}'
        : formatDateWithWeekday(day);

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      clipBehavior: Clip.antiAlias,
      child: Theme(
        data: theme.copyWith(
          dividerColor: Colors.transparent,
          splashColor: scheme.primary.withValues(alpha: 0.08),
        ),
        child: ExpansionTile(
          initiallyExpanded: isToday && entries.isNotEmpty,
          tilePadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
          childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          shape: const Border(),
          collapsedShape: const Border(),
          title: Text(
            title,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              entries.isEmpty
                  ? '没有记录'
                  : '${entries.length} 条 · 蛋白 ${NutritionCalc.formatNumber(totals.protein)} g'
                      ' · 碳水 ${NutritionCalc.formatNumber(totals.carbs)} g'
                      ' · 脂肪 ${NutritionCalc.formatNumber(totals.fat)} g',
              style: TextStyle(
                fontSize: 12,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          trailing: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: <Widget>[
              Text(
                NutritionCalc.formatNumber(totals.calories),
                style: theme.textTheme.titleLarge?.copyWith(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                ),
              ),
              Text(
                '千卡',
                style: TextStyle(
                  fontSize: 10.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          children: <Widget>[
            if (entries.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Row(
                  children: <Widget>[
                    Icon(
                      Icons.inbox_outlined,
                      size: 18,
                      color: scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '这一天还没有记录',
                      style: TextStyle(
                        fontSize: 13,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              )
            else
              for (final MealEntry entry in entries)
                _HistoryEntryRow(entry: entry),
          ],
        ),
      ),
    );
  }
}

class _HistoryEntryRow extends ConsumerWidget {
  const _HistoryEntryRow({required this.entry});

  final MealEntry entry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final MacroTotals totals = entry.totals;
    final bool showDiabetes = ref.watch(diabetesActiveProvider);
    final bool highGi = showDiabetes && HighGiFoods.entryHasHighGi(entry);
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => showEntryDetailSheet(context, entry),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
        child: Row(
          children: <Widget>[
            Container(
              width: 36,
              height: 36,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: scheme.primary.withValues(alpha: 0.1),
                shape: BoxShape.circle,
              ),
              child: Text(
                entry.mealType.emoji,
                style: const TextStyle(fontSize: 17),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    entry.summaryTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${formatTime(entry.createdAt)} · ${entry.mealType.label}'
                    ' · 蛋白 ${NutritionCalc.formatNumber(totals.protein)} g'
                    ' · 碳水 ${NutritionCalc.formatNumber(totals.carbs)} g'
                    '${highGi ? ' · 含升糖较快食物' : ''}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: highGi
                          ? AppColors.overTarget
                          : scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            Text(
              '${NutritionCalc.formatNumber(totals.calories)} 千卡',
              style: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w800,
              ),
            ),
            IconButton(
              onPressed: () async {
                final bool confirmed = await showConfirmDialog(
                  context,
                  title: '删除这条记录？',
                  message: '「${entry.summaryTitle}」删除后无法恢复。',
                );
                if (!confirmed) return;
                await deleteEntryWithImage(ref, entry);
              },
              tooltip: '删除',
              visualDensity: VisualDensity.compact,
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              padding: EdgeInsets.zero,
              iconSize: 18,
              icon: const Icon(
                Icons.delete_outline_rounded,
                color: AppColors.overTarget,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 近 7 天柱状图画笔（热量或蛋白质），带目标虚线与今日高亮。
class SevenDayBarPainter extends CustomPainter {
  const SevenDayBarPainter({
    required this.values,
    required this.labels,
    required this.target,
    required this.barColor,
    required this.textColor,
    required this.secondaryTextColor,
    required this.gridColor,
    this.highlightIndex = 6,
  });

  final List<double> values;
  final List<String> labels;
  final double target;
  final Color barColor;
  final Color textColor;
  final Color secondaryTextColor;
  final Color gridColor;
  final int highlightIndex;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty || size.width <= 0 || size.height <= 0) return;

    const double topPadding = 24;
    const double bottomPadding = 24;
    final double chartHeight = size.height - topPadding - bottomPadding;
    final double chartWidth = size.width;
    if (chartHeight <= 0) return;

    final double maxValue = values.fold<double>(
      math.max(target, 0),
      (double previous, double value) => math.max(previous, value),
    );
    final double yMax = maxValue <= 0 ? 1.0 : maxValue * 1.18;

    // 背景横向网格线。
    final Paint gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    for (var i = 0; i <= 2; i++) {
      final double y = topPadding + chartHeight * (1 - i / 2);
      canvas.drawLine(Offset(0, y), Offset(chartWidth, y), gridPaint);
    }

    final double slot = chartWidth / values.length;
    final double barWidth = math.min(26.0, slot * 0.52);

    for (var i = 0; i < values.length; i++) {
      final double value = values[i];
      final bool highlight = i == highlightIndex;
      final double barHeight =
          value <= 0 ? 0 : math.max(4.0, (value / yMax) * chartHeight);
      final double left = slot * i + (slot - barWidth) / 2;
      final double top = topPadding + chartHeight - barHeight;

      if (value > 0) {
        final RRect rect = RRect.fromRectAndRadius(
          Rect.fromLTWH(left, top, barWidth, barHeight),
          const Radius.circular(7),
        );
        final Paint barPaint = Paint()
          ..color = highlight ? barColor : barColor.withValues(alpha: 0.42);
        canvas.drawRRect(rect, barPaint);
      }

      // 柱顶数值。
      final TextPainter valuePainter = TextPainter(
        text: TextSpan(
          text: value <= 0 ? '0' : _shortNumber(value),
          style: TextStyle(
            fontSize: 10,
            fontWeight: highlight ? FontWeight.w800 : FontWeight.w600,
            color: highlight ? textColor : secondaryTextColor,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout(maxWidth: slot);
      valuePainter.paint(
        canvas,
        Offset(
          slot * i + (slot - valuePainter.width) / 2,
          math.max(0, top - valuePainter.height - 3),
        ),
      );

      // 底部日期标签。
      final TextPainter labelPainter = TextPainter(
        text: TextSpan(
          text: i < labels.length ? labels[i] : '',
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: highlight ? FontWeight.w700 : FontWeight.w500,
            color: highlight ? textColor : secondaryTextColor,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout(maxWidth: slot);
      labelPainter.paint(
        canvas,
        Offset(
          slot * i + (slot - labelPainter.width) / 2,
          topPadding + chartHeight + 6,
        ),
      );
    }

    // 目标虚线。
    if (target > 0) {
      final double y = topPadding + chartHeight - (target / yMax) * chartHeight;
      final Paint dashPaint = Paint()
        ..color = secondaryTextColor.withValues(alpha: 0.75)
        ..strokeWidth = 1.2;
      double x = 0;
      while (x < chartWidth) {
        canvas.drawLine(
          Offset(x, y),
          Offset(math.min(x + 5, chartWidth), y),
          dashPaint,
        );
        x += 9;
      }
      final TextPainter targetPainter = TextPainter(
        text: TextSpan(
          text: '目标 ${_shortNumber(target)}',
          style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w600,
            color: secondaryTextColor,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout();
      targetPainter.paint(
        canvas,
        Offset(
          chartWidth - targetPainter.width,
          math.max(0, y - targetPainter.height - 2),
        ),
      );
    }
  }

  String _shortNumber(double value) {
    if (value >= 1000) {
      final double k = value / 1000;
      if (k == k.roundToDouble()) return '${k.toInt()}k';
      return '${k.toStringAsFixed(1)}k';
    }
    return value.round().toString();
  }

  @override
  bool shouldRepaint(covariant SevenDayBarPainter oldDelegate) {
    if (oldDelegate.target != target ||
        oldDelegate.barColor != barColor ||
        oldDelegate.textColor != textColor ||
        oldDelegate.secondaryTextColor != secondaryTextColor ||
        oldDelegate.gridColor != gridColor ||
        oldDelegate.highlightIndex != highlightIndex) {
      return true;
    }
    if (oldDelegate.values.length != values.length ||
        oldDelegate.labels.length != labels.length) {
      return true;
    }
    for (var i = 0; i < values.length; i++) {
      if (oldDelegate.values[i] != values[i]) return true;
    }
    for (var i = 0; i < labels.length; i++) {
      if (oldDelegate.labels[i] != labels[i]) return true;
    }
    return false;
  }
}
