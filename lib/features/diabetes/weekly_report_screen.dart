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

/// 周报：近 7 日碳水达标率、血糖均值/波动、问题餐次清单。
class WeeklyReportScreen extends ConsumerWidget {
  const WeeklyReportScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final List<MealEntry> entries =
        ref.watch(entriesProvider).asData?.value ?? const <MealEntry>[];
    final List<GlucoseEntry> glucose = ref.watch(glucoseProvider);
    final double budget = ref.watch(carbBudgetProvider);
    final WeeklyReport report = WeeklyReport.build(
      entries: entries,
      glucose: glucose,
      dailyBudgetGrams: budget,
    );
    final double perMeal = CarbBudget.perMealBudgetGrams(budget);

    return Scaffold(
      appBar: AppBar(title: const Text('周报')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
        children: <Widget>[
          SectionCard(
            title: '近 7 日碳水',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '每日碳水预算 ${NutritionCalc.formatNumber(budget)} g'
                  '（单餐参考 ${NutritionCalc.formatNumber(perMeal)} g）',
                  style: TextStyle(color: scheme.onSurfaceVariant),
                ),
                const SizedBox(height: 10),
                Text(
                  report.carbComplianceRate == null
                      ? '近 7 日暂无餐食记录，记录后这里会显示达标率。'
                      : '碳水达标率 ${(report.carbComplianceRate! * 100).round()}%'
                          '（有记录天数中未超预算的比例）',
                  style: theme.textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 14),
                for (final DayCarbStat stat in report.days)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 9),
                    child: Row(
                      children: <Widget>[
                        SizedBox(
                          width: 86,
                          child: Text(
                            '${formatDateCn(stat.day)} ${weekdayLabel(stat.day)}',
                            style: const TextStyle(fontSize: 13),
                          ),
                        ),
                        Expanded(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(6),
                            child: LinearProgressIndicator(
                              value: stat.hasMeals
                                  ? stat.ratio.clamp(0, 1).toDouble()
                                  : 0,
                              minHeight: 9,
                              backgroundColor: scheme.surfaceContainerHighest,
                              color: !stat.hasMeals
                                  ? scheme.outlineVariant
                                  : stat.withinBudget
                                      ? AppColors.success
                                      : AppColors.overTarget,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        SizedBox(
                          width: 92,
                          child: Text(
                            stat.hasMeals
                                ? '${NutritionCalc.formatNumber(stat.carbsGrams)} / '
                                    '${NutritionCalc.formatNumber(stat.budgetGrams)} g'
                                : '无记录',
                            textAlign: TextAlign.right,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: stat.hasMeals && !stat.withinBudget
                                  ? AppColors.overTarget
                                  : scheme.onSurfaceVariant,
                              fontWeight: stat.hasMeals && !stat.withinBudget
                                  ? FontWeight.w700
                                  : FontWeight.normal,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          SectionCard(
            title: '近 7 日血糖',
            child: report.glucoseCount == 0
                ? Text(
                    '近 7 日暂无血糖记录。',
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        '共 ${report.glucoseCount} 条 · 均值 '
                        '${report.glucoseAverage!.toStringAsFixed(1)} mmol/L',
                        style: theme.textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '波动：最低 ${report.glucoseMin!.toStringAsFixed(1)} · '
                        '最高 ${report.glucoseMax!.toStringAsFixed(1)} · '
                        '极差 ${report.glucoseRange!.toStringAsFixed(1)} mmol/L',
                        style: TextStyle(color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ),
          ),
          const SizedBox(height: 14),
          SectionCard(
            title: '问题餐次',
            child: report.problemMeals.isEmpty
                ? Text(
                    '近 7 日没有碳水超单餐预算或含高 GI 食物的餐次。',
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        '碳水超过单餐预算（${NutritionCalc.formatNumber(perMeal)} g）'
                        '或含升糖较快食物的餐次：',
                        style: TextStyle(
                          fontSize: 13,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 10),
                      for (final MealEntry meal in report.problemMeals)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(10),
                            onTap: () => showEntryDetailSheet(context, meal),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Row(
                                  children: <Widget>[
                                    Text(meal.mealType.emoji),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        '${formatDateWithWeekday(meal.createdAt)} '
                                        '${formatTime(meal.createdAt)} · '
                                        '${meal.summaryTitle}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                    Text(
                                      '碳水 ${NutritionCalc.formatNumber(meal.totals.carbs)} g',
                                      style: TextStyle(
                                        fontWeight: FontWeight.w700,
                                        color: meal.totals.carbs > perMeal
                                            ? AppColors.overTarget
                                            : null,
                                      ),
                                    ),
                                  ],
                                ),
                                if (HighGiFoods.entryHasHighGi(
                                    meal)) ...<Widget>[
                                  const SizedBox(height: 3),
                                  Text(
                                    '含升糖较快的食物：'
                                    '${HighGiFoods.highGiItems(meal).map((item) => item.name).join('、')}'
                                    '，可留意份量与搭配',
                                    style: const TextStyle(
                                      fontSize: 12.5,
                                      color: AppColors.overTarget,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
          ),
          const SizedBox(height: 14),
          Text(
            AppConstants.diabetesDisclaimer,
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}
