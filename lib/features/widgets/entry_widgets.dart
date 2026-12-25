import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/date_utils.dart';
import '../../core/utils/nutrition_calc.dart';
import '../../models/diabetes_models.dart';
import '../../models/meal_models.dart';
import '../../providers.dart';
import '../../services/meal_image_store.dart';

/// 统一样式的圆角卡片容器。
class SectionCard extends StatelessWidget {
  const SectionCard({
    super.key,
    required this.child,
    this.title,
    this.trailing,
    this.padding = const EdgeInsets.all(16),
  });

  final Widget child;
  final String? title;
  final Widget? trailing;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: padding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (title != null) ...<Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      title!,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (trailing != null) trailing!,
                ],
              ),
              const SizedBox(height: 12),
            ],
            child,
          ],
        ),
      ),
    );
  }
}

/// 「演示数据」小徽标。
class DemoBadge extends StatelessWidget {
  const DemoBadge({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: AppColors.demoBadge.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(8),
      ),
      child: const Text(
        '演示数据',
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          color: Color(0xFFB45309),
        ),
      ),
    );
  }
}

/// 首页 / 历史页的用餐记录卡片。
class MealEntryCard extends StatelessWidget {
  const MealEntryCard({
    super.key,
    required this.entry,
    this.onTap,
    this.showDiabetesHints = false,
  });

  final MealEntry entry;
  final VoidCallback? onTap;

  /// 糖尿病模式生效时显示高 GI 红色提示。
  final bool showDiabetesHints;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final MacroTotals totals = entry.totals;
    final bool hasImage =
        entry.imagePath != null && entry.imagePath!.isNotEmpty;

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: theme.cardTheme.color ?? scheme.surface,
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: scheme.outlineVariant.withValues(alpha: 0.45),
              ),
            ),
            child: Row(
              children: <Widget>[
                ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: SizedBox(
                    width: 52,
                    height: 52,
                    child: hasImage
                        ? Image.file(
                            resolveMealImageFile(entry.imagePath!),
                            fit: BoxFit.cover,
                            errorBuilder: (
                              BuildContext context,
                              Object error,
                              StackTrace? stackTrace,
                            ) {
                              return _EmojiBox(mealType: entry.mealType);
                            },
                          )
                        : _EmojiBox(mealType: entry.mealType),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Flexible(
                            child: Text(
                              entry.summaryTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodyLarge?.copyWith(
                                fontWeight: FontWeight.w700,
                                fontSize: 15.5,
                              ),
                            ),
                          ),
                          if (entry.isDemo) ...<Widget>[
                            const SizedBox(width: 6),
                            const DemoBadge(),
                          ],
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '${formatTime(entry.createdAt)} · ${entry.items.length} 项'
                        ' · 蛋白 ${NutritionCalc.formatNumber(totals.protein)}g'
                        ' · 碳水 ${NutritionCalc.formatNumber(totals.carbs)}g',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      if (entry.note.isNotEmpty) ...<Widget>[
                        const SizedBox(height: 3),
                        Text(
                          '备注：${entry.note}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                      if (showDiabetesHints &&
                          HighGiFoods.entryHasHighGi(entry)) ...<Widget>[
                        const SizedBox(height: 4),
                        Row(
                          children: <Widget>[
                            const Icon(
                              Icons.warning_amber_rounded,
                              size: 14,
                              color: AppColors.overTarget,
                            ),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                HighGiFoods.hint,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.overTarget,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: <Widget>[
                    Text(
                      NutritionCalc.formatNumber(totals.calories),
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                        fontSize: 21,
                      ),
                    ),
                    Text(
                      '千卡',
                      style: TextStyle(
                        fontSize: 11,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _EmojiBox extends StatelessWidget {
  const _EmojiBox({required this.mealType});

  final MealType mealType;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Container(
      color: scheme.primary.withValues(alpha: 0.12),
      alignment: Alignment.center,
      child: Text(
        mealType.emoji,
        style: const TextStyle(fontSize: 24),
      ),
    );
  }
}

/// 通用确认对话框，返回用户是否确认。
Future<bool> showConfirmDialog(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = '删除',
  bool destructive = true,
}) async {
  final bool? result = await showDialog<bool>(
    context: context,
    builder: (BuildContext dialogContext) {
      return AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: destructive
                ? FilledButton.styleFrom(
                    backgroundColor: AppColors.overTarget,
                    minimumSize: const Size(88, 44),
                  )
                : FilledButton.styleFrom(minimumSize: const Size(88, 44)),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(confirmLabel),
          ),
        ],
      );
    },
  );
  return result ?? false;
}

/// 删除记录并尝试清理本地图片文件。
Future<void> deleteEntryWithImage(WidgetRef ref, MealEntry entry) async {
  await ref.read(entriesProvider.notifier).deleteEntry(entry.id);
  final String? path = entry.imagePath;
  if (path != null && path.isNotEmpty) {
    try {
      final File file = resolveMealImageFile(path);
      if (await file.exists()) await file.delete();
    } catch (_) {
      // 图片清理失败不影响记录删除。
    }
  }
}

/// 打开一条记录的详情底部弹层。
Future<void> showEntryDetailSheet(
  BuildContext context,
  MealEntry entry,
) {
  return showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (BuildContext context) => _EntryDetailSheet(entry: entry),
  );
}

class _EntryDetailSheet extends ConsumerWidget {
  const _EntryDetailSheet({required this.entry});

  final MealEntry entry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final MacroTotals totals = entry.totals;
    final bool showDiabetes = ref.watch(diabetesActiveProvider);
    final double maxHeight = MediaQuery.of(context).size.height * 0.86;

    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Row(
              children: <Widget>[
                Text(entry.mealType.emoji,
                    style: const TextStyle(fontSize: 26)),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        '${entry.mealType.label} · ${entry.summaryTitle}',
                        style:
                            theme.textTheme.titleLarge?.copyWith(fontSize: 19),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${formatFullDate(entry.createdAt)} ${formatTime(entry.createdAt)}',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (entry.isDemo) const DemoBadge(),
              ],
            ),
            if (entry.note.isNotEmpty) ...<Widget>[
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  '备注：${entry.note}',
                  style: const TextStyle(fontSize: 13.5),
                ),
              ),
            ],
            const SizedBox(height: 16),
            Row(
              children: <Widget>[
                Expanded(
                  child: _StatTile(
                    label: '热量',
                    value: NutritionCalc.formatNumber(totals.calories),
                    unit: '千卡',
                    color: AppColors.calories,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _StatTile(
                    label: '蛋白质',
                    value: NutritionCalc.formatNumber(totals.protein),
                    unit: 'g',
                    color: AppColors.protein,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _StatTile(
                    label: '碳水',
                    value: NutritionCalc.formatNumber(totals.carbs),
                    unit: 'g',
                    color: AppColors.carbs,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _StatTile(
                    label: '脂肪',
                    value: NutritionCalc.formatNumber(totals.fat),
                    unit: 'g',
                    color: AppColors.fat,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
            Text('菜品明细', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            for (final FoodItem item in entry.items)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: Text(
                            item.estimated ? '${item.name} · 估算' : item.name,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: showDiabetes &&
                                      HighGiFoods.isHighGi(item.name)
                                  ? AppColors.overTarget
                                  : null,
                            ),
                          ),
                        ),
                        Text(
                          '${NutritionCalc.formatNumber(item.calories)} 千卡',
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${NutritionCalc.formatNumber(item.portionGrams)} g'
                      ' · 蛋白 ${NutritionCalc.formatNumber(item.protein)} g'
                      ' · 碳水 ${NutritionCalc.formatNumber(item.carbs)} g'
                      ' · 脂肪 ${NutritionCalc.formatNumber(item.fat)} g',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            if (showDiabetes && HighGiFoods.entryHasHighGi(entry)) ...<Widget>[
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.overTarget.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  '本餐碳水 ${NutritionCalc.formatNumber(totals.carbs)} g，'
                  '含升糖较快的食物（'
                  '${HighGiFoods.highGiItems(entry).map((item) => item.name).join('、')}'
                  '），可留意份量与搭配。${AppConstants.diabetesDisclaimer}',
                  style: const TextStyle(
                    fontSize: 13,
                    height: 1.5,
                    color: AppColors.overTarget,
                  ),
                ),
              ),
              const SizedBox(height: 12),
            ],
            if (entry.healthTip.isNotEmpty) ...<Widget>[
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.success.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    const Icon(
                      Icons.lightbulb_outline_rounded,
                      size: 18,
                      color: AppColors.success,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        entry.healthTip,
                        style: const TextStyle(fontSize: 13.5),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
            ],
            Text(
              '置信度 ${(entry.confidence * 100).round()}% · '
              '${AppConstants.shortDisclaimer}',
              style: TextStyle(
                fontSize: 12,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            OutlinedButton.icon(
              onPressed: () async {
                final bool confirmed = await showConfirmDialog(
                  context,
                  title: '删除这条记录？',
                  message: '「${entry.summaryTitle}」删除后无法恢复。',
                );
                if (!confirmed) return;
                await deleteEntryWithImage(ref, entry);
                if (context.mounted) Navigator.of(context).pop();
              },
              icon: const Icon(Icons.delete_outline_rounded),
              label: const Text('删除这条记录'),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.overTarget,
                side: BorderSide(
                  color: AppColors.overTarget.withValues(alpha: 0.5),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StatTile extends StatelessWidget {
  const _StatTile({
    required this.label,
    required this.value,
    required this.unit,
    required this.color,
  });

  final String label;
  final String value;
  final String unit;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        children: <Widget>[
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              value,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                color: color,
              ),
            ),
          ),
          Text(
            unit,
            style: TextStyle(
              fontSize: 10.5,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
