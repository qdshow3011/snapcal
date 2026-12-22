import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/date_utils.dart';
import '../../core/utils/nutrition_calc.dart';
import '../../models/app_settings.dart';
import '../../models/meal_models.dart';
import '../../models/server_config.dart';
import '../../providers.dart';
import '../../services/sync_service.dart';
import '../diabetes/glucose_screen.dart';
import '../diabetes/weekly_report_screen.dart';
import '../membership/membership_screen.dart';
import '../settings/settings_screen.dart';
import '../widgets/entry_widgets.dart';

/// 今日看板：热量圆环、三大营养素进度、按餐次分组的记录卡片。
class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  void _shiftDay(int delta) {
    final DateTime today = dateOnly(DateTime.now());
    final DateTime selected = ref.read(selectedDayProvider);
    final DateTime next = DateTime(
      selected.year,
      selected.month,
      selected.day + delta,
    );
    if (next.isAfter(today)) return;
    ref.read(selectedDayProvider.notifier).state = next;
  }

  void _goToToday() {
    ref.read(selectedDayProvider.notifier).state = dateOnly(DateTime.now());
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final DateTime today = dateOnly(DateTime.now());
    final DateTime selectedDay = ref.watch(selectedDayProvider);
    final bool isToday = isSameDay(selectedDay, today);

    final AsyncValue<List<MealEntry>> entriesState = ref.watch(entriesProvider);
    final List<MealEntry> entries =
        ref.watch(entriesForDayProvider(selectedDay));
    final RecognitionEngine engine = ref.watch(
      settingsProvider.select((settings) => settings.engine),
    );
    final MacroTotals totals = ref.watch(dayTotalsProvider(selectedDay));
    final DailyTarget target = ref.watch(
      settingsProvider.select((settings) => settings.dailyTarget),
    );

    final double remaining = target.calories - totals.calories;
    final bool over = remaining < 0;
    final double progress = NutritionCalc.ratio(
      totals.calories,
      target.calories,
    );

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Text(AppConstants.appName),
            Text(
              formatFullDate(selectedDay),
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        actions: <Widget>[
          if (!isToday)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: TextButton(
                onPressed: _goToToday,
                child: const Text('回到今天'),
              ),
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 130),
        children: <Widget>[
          _buildDaySelector(context, selectedDay, isToday),
          const _AnnouncementBanner(),
          const _UpgradeBanner(),
          const _SyncStatusRow(),
          if (engine == RecognitionEngine.demo) ...<Widget>[
            const SizedBox(height: 12),
            _DemoBanner(
              onOpenSettings: () {
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (BuildContext context) => const SettingsScreen(),
                  ),
                );
              },
            ),
          ],
          if (entriesState.isLoading && !entriesState.hasValue) ...<Widget>[
            const SizedBox(height: 12),
            const _EntriesLoadingCard(),
          ] else if (entriesState.hasError &&
              !entriesState.hasValue) ...<Widget>[
            const SizedBox(height: 12),
            _EntriesErrorCard(
              error: entriesState.error!,
              onRetry: () => ref.invalidate(entriesProvider),
            ),
          ],
          const SizedBox(height: 12),
          _buildCalorieCard(context, totals, target, remaining, over, progress),
          const SizedBox(height: 12),
          _buildMacroCard(context, totals, target),
          _DiabetesHomeCard(
            dayCarbs: totals.carbs,
            isToday: isToday,
          ),
          const SizedBox(height: 18),
          if (entries.isEmpty &&
              !entriesState.isLoading &&
              !entriesState.hasError)
            _EmptyDayCard(isToday: isToday)
          else
            ..._buildMealSections(context, entries),
        ],
      ),
    );
  }

  Widget _buildDaySelector(
    BuildContext context,
    DateTime selectedDay,
    bool isToday,
  ) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Row(
      children: <Widget>[
        IconButton(
          onPressed: () => _shiftDay(-1),
          tooltip: '前一天',
          icon: const Icon(Icons.chevron_left_rounded),
        ),
        Expanded(
          child: Column(
            children: <Widget>[
              Text(
                relativeDayLabel(selectedDay, DateTime.now()),
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                formatDateWithWeekday(selectedDay),
                style: TextStyle(
                  fontSize: 12.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        IconButton(
          onPressed: isToday ? null : () => _shiftDay(1),
          tooltip: '后一天',
          icon: const Icon(Icons.chevron_right_rounded),
        ),
      ],
    );
  }

  Widget _buildCalorieCard(
    BuildContext context,
    MacroTotals totals,
    DailyTarget target,
    double remaining,
    bool over,
    double progress,
  ) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final Color ringColor = over ? AppColors.overTarget : AppColors.calories;

    return SectionCard(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 16),
      child: Column(
        children: <Widget>[
          SizedBox(
            width: 188,
            height: 188,
            child: Stack(
              alignment: Alignment.center,
              children: <Widget>[
                CustomPaint(
                  size: const Size(188, 188),
                  painter: CalorieRingPainter(
                    progress: progress.clamp(0.0, 1.0).toDouble(),
                    color: ringColor,
                    trackColor: scheme.outlineVariant.withValues(alpha: 0.32),
                    strokeWidth: 15,
                  ),
                ),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      over ? '已超出' : '还可摄入',
                      style: TextStyle(
                        fontSize: 13,
                        color: scheme.onSurfaceVariant,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      NutritionCalc.formatNumber(remaining.abs()),
                      style: theme.textTheme.headlineLarge?.copyWith(
                        fontSize: 42,
                        fontWeight: FontWeight.w800,
                        height: 1.05,
                        color: ringColor,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '千卡',
                      style: TextStyle(
                        fontSize: 13,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: <Widget>[
              Expanded(
                child: _RingStat(
                  label: '已摄入',
                  value: '${NutritionCalc.formatNumber(totals.calories)} 千卡',
                ),
              ),
              Container(
                width: 1,
                height: 30,
                color: scheme.outlineVariant.withValues(alpha: 0.5),
              ),
              Expanded(
                child: _RingStat(
                  label: '每日目标',
                  value: '${NutritionCalc.formatNumber(target.calories)} 千卡',
                ),
              ),
              Container(
                width: 1,
                height: 30,
                color: scheme.outlineVariant.withValues(alpha: 0.5),
              ),
              Expanded(
                child: _RingStat(
                  label: '进度',
                  value: '${(progress * 100).round()}%',
                ),
              ),
            ],
          ),
          if (over) ...<Widget>[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: AppColors.overTarget.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                '已超出目标 ${NutritionCalc.formatNumber(remaining.abs())} 千卡，'
                '下一餐清淡一点吧。',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.overTarget,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildMacroCard(
    BuildContext context,
    MacroTotals totals,
    DailyTarget target,
  ) {
    return SectionCard(
      title: '三大营养素',
      trailing: Text(
        AppConstants.shortDisclaimer,
        style: TextStyle(
          fontSize: 11.5,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
      child: Column(
        children: <Widget>[
          _MacroBar(
            label: '蛋白质',
            consumed: totals.protein,
            target: target.protein,
            color: AppColors.protein,
          ),
          const SizedBox(height: 14),
          _MacroBar(
            label: '碳水',
            consumed: totals.carbs,
            target: target.carbs,
            color: AppColors.carbs,
          ),
          const SizedBox(height: 14),
          _MacroBar(
            label: '脂肪',
            consumed: totals.fat,
            target: target.fat,
            color: AppColors.fat,
          ),
        ],
      ),
    );
  }

  List<Widget> _buildMealSections(
    BuildContext context,
    List<MealEntry> entries,
  ) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final List<Widget> children = <Widget>[];

    for (final MealType mealType in MealType.values) {
      final List<MealEntry> group =
          entries.where((entry) => entry.mealType == mealType).toList();
      if (group.isEmpty) continue;

      final MacroTotals groupTotals = MacroTotals.fromItems(
        group.expand((entry) => entry.items),
      );

      children.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 8, top: 4),
          child: Row(
            children: <Widget>[
              Text(mealType.emoji, style: const TextStyle(fontSize: 18)),
              const SizedBox(width: 6),
              Text(
                mealType.label,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const Spacer(),
              Text(
                '${group.length} 条 · ${NutritionCalc.formatNumber(groupTotals.calories)} 千卡'
                ' · 碳水 ${NutritionCalc.formatNumber(groupTotals.carbs)} g',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );

      for (final MealEntry entry in group) {
        children.add(
          MealEntryCard(
            entry: entry,
            showDiabetesHints: ref.watch(diabetesActiveProvider),
            onTap: () => showEntryDetailSheet(context, entry),
          ),
        );
      }
      children.add(const SizedBox(height: 8));
    }

    children.add(
      Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Text(
          AppConstants.disclaimer,
          style: TextStyle(
            fontSize: 11.5,
            height: 1.5,
            color: scheme.onSurfaceVariant,
          ),
        ),
      ),
    );
    return children;
  }
}

class _RingStat extends StatelessWidget {
  const _RingStat({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Column(
      children: <Widget>[
        Text(
          label,
          style: TextStyle(
            fontSize: 12,
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 3),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            value,
            style: theme.textTheme.bodyLarge?.copyWith(
              fontWeight: FontWeight.w700,
              fontSize: 14.5,
            ),
          ),
        ),
      ],
    );
  }
}

class _MacroBar extends StatelessWidget {
  const _MacroBar({
    required this.label,
    required this.consumed,
    required this.target,
    required this.color,
  });

  final String label;
  final double consumed;
  final double target;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final double ratio = NutritionCalc.ratio(consumed, target);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Container(
              width: 9,
              height: 9,
              decoration: BoxDecoration(
                color: color,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 7),
            Text(
              label,
              style: const TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            const Spacer(),
            Text(
              NutritionCalc.formatNumber(consumed),
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w800,
                color: consumed > target && target > 0
                    ? AppColors.overTarget
                    : scheme.onSurface,
              ),
            ),
            Text(
              ' / ${NutritionCalc.formatNumber(target)} g',
              style: TextStyle(
                fontSize: 13,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        const SizedBox(height: 7),
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: LinearProgressIndicator(
            value: ratio.clamp(0.0, 1.0).toDouble(),
            minHeight: 10,
            backgroundColor: color.withValues(alpha: 0.14),
            valueColor: AlwaysStoppedAnimation<Color>(color),
          ),
        ),
      ],
    );
  }
}

class _EmptyDayCard extends StatelessWidget {
  const _EmptyDayCard({required this.isToday});

  final bool isToday;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 30),
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: scheme.primary.withValues(alpha: 0.18),
          width: 1,
        ),
      ),
      child: Column(
        children: <Widget>[
          Icon(
            Icons.restaurant_rounded,
            size: 44,
            color: scheme.primary.withValues(alpha: 0.75),
          ),
          const SizedBox(height: 12),
          Text(
            isToday ? '今天还没有记录' : '这一天没有记录',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            isToday ? '点下方的相机按钮，拍一张照片就能估算这餐的热量与营养。' : '切换到今天，记录你的下一餐吧。',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13.5,
              height: 1.5,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 14),
          Text(
            AppConstants.disclaimer,
            textAlign: TextAlign.center,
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

/// 今日热量圆环画笔（纯 CustomPainter，无第三方图表依赖）。
class CalorieRingPainter extends CustomPainter {
  const CalorieRingPainter({
    required this.progress,
    required this.color,
    required this.trackColor,
    this.strokeWidth = 14,
  });

  final double progress;
  final Color color;
  final Color trackColor;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final Offset center = size.center(Offset.zero);
    final double radius = (size.shortestSide - strokeWidth) / 2;
    if (radius <= 0) return;

    final Paint trackPaint = Paint()
      ..color = trackColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;
    canvas.drawCircle(center, radius, trackPaint);

    final double clamped = progress.clamp(0.0, 1.0).toDouble();
    if (clamped <= 0) return;

    final Paint arcPaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;
    final Rect rect = Rect.fromCircle(center: center, radius: radius);
    canvas.drawArc(
      rect,
      -math.pi / 2,
      2 * math.pi * clamped,
      false,
      arcPaint,
    );
  }

  @override
  bool shouldRepaint(covariant CalorieRingPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.color != color ||
        oldDelegate.trackColor != trackColor ||
        oldDelegate.strokeWidth != strokeWidth;
  }
}

class _DemoBanner extends StatelessWidget {
  const _DemoBanner({required this.onOpenSettings});

  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
      decoration: BoxDecoration(
        color: AppColors.demoBadge.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: AppColors.demoBadge.withValues(alpha: 0.4),
        ),
      ),
      child: Row(
        children: <Widget>[
          const Icon(
            Icons.science_outlined,
            size: 20,
            color: AppColors.demoBadge,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '当前是演示模式：识别结果为内置示例数据，不计入每日总量。',
              style: TextStyle(
                fontSize: 13,
                height: 1.45,
                color: scheme.onSurface,
              ),
            ),
          ),
          TextButton(
            onPressed: onOpenSettings,
            child: const Text('去设置切换'),
          ),
        ],
      ),
    );
  }
}

class _EntriesLoadingCard extends StatelessWidget {
  const _EntriesLoadingCard();

  @override
  Widget build(BuildContext context) {
    return const SectionCard(
      child: Row(
        children: <Widget>[
          SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2.2),
          ),
          SizedBox(width: 12),
          Text('正在加载记录…', style: TextStyle(fontSize: 14)),
        ],
      ),
    );
  }
}

class _EntriesErrorCard extends StatelessWidget {
  const _EntriesErrorCard({required this.error, required this.onRetry});

  final Object error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              const Icon(
                Icons.error_outline_rounded,
                size: 20,
                color: AppColors.overTarget,
              ),
              const SizedBox(width: 8),
              const Text(
                '记录加载失败',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '$error',
            style: TextStyle(
              fontSize: 13,
              height: 1.5,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: onRetry,
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('重试'),
          ),
        ],
      ),
    );
  }
}

/// 服务器公告横幅：可关闭，当日不重复展示同一公告。
class _AnnouncementBanner extends ConsumerStatefulWidget {
  const _AnnouncementBanner();

  @override
  ConsumerState<_AnnouncementBanner> createState() =>
      _AnnouncementBannerState();
}

class _AnnouncementBannerState extends ConsumerState<_AnnouncementBanner> {
  String? _dismissedText;

  @override
  Widget build(BuildContext context) {
    final ServerConfig config = ref.watch(serverConfigProvider);
    final String announcement = config.announcement.trim();
    if (announcement.isEmpty || announcement == _dismissedText) {
      return const SizedBox.shrink();
    }
    if (ref.read(syncStoreProvider).announcementDismissedToday(announcement)) {
      return const SizedBox.shrink();
    }
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Material(
        color: scheme.primaryContainer,
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(
                Icons.campaign_outlined,
                size: 20,
                color: scheme.onPrimaryContainer,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  announcement,
                  style: TextStyle(
                    fontSize: 13.5,
                    height: 1.5,
                    color: scheme.onPrimaryContainer,
                  ),
                ),
              ),
              IconButton(
                tooltip: '关闭公告',
                icon: const Icon(Icons.close_rounded, size: 20),
                color: scheme.onPrimaryContainer,
                onPressed: () async {
                  await ref
                      .read(syncStoreProvider)
                      .dismissAnnouncement(announcement);
                  if (mounted) {
                    setState(() => _dismissedText = announcement);
                  }
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// min_version 高于当前版本时提示升级。
class _UpgradeBanner extends ConsumerWidget {
  const _UpgradeBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ServerConfig config = ref.watch(serverConfigProvider);
    if (!config.needsUpgrade(AppConstants.appVersion)) {
      return const SizedBox.shrink();
    }
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Material(
        color: scheme.errorContainer,
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: <Widget>[
              Icon(
                Icons.system_update_alt_rounded,
                size: 20,
                color: scheme.onErrorContainer,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '当前版本 v${AppConstants.appVersion} 低于最低支持版本 '
                  'v${config.minVersion}，请更新 App 后继续使用。',
                  style: TextStyle(
                    fontSize: 13.5,
                    height: 1.5,
                    color: scheme.onErrorContainer,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 同步状态一行：已同步/同步中/离线待同步/会员功能，可点立即同步。
class _SyncStatusRow extends ConsumerWidget {
  const _SyncStatusRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final SyncState sync = ref.watch(syncProvider);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final (IconData icon, String text) = switch (sync.status) {
      SyncStatus.syncing => (Icons.sync_rounded, '同步中…'),
      SyncStatus.synced => (
          Icons.cloud_done_outlined,
          sync.lastSyncedAt == null
              ? '已同步'
              : '已同步 · ${formatTime(sync.lastSyncedAt!)}'
        ),
      SyncStatus.offlinePending => (Icons.cloud_off_outlined, '离线待同步，本地数据已保留'),
      SyncStatus.memberOnly => (Icons.lock_outline_rounded, '云同步为会员功能'),
      SyncStatus.idle => (Icons.cloud_outlined, '尚未同步'),
    };
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        children: <Widget>[
          Icon(icon, size: 17, color: scheme.onSurfaceVariant),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 12.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          if (sync.status == SyncStatus.memberOnly)
            TextButton(
              onPressed: () => showMembershipUpsell(
                context,
                featureName: '云同步',
              ),
              child: const Text('了解会员'),
            )
          else
            TextButton(
              onPressed: sync.status == SyncStatus.syncing
                  ? null
                  : () => ref.read(syncProvider.notifier).syncNow(),
              child: const Text('立即同步'),
            ),
        ],
      ),
    );
  }
}

/// 糖尿病管理首页卡：今日碳水预算进度/超支预警 + 血糖/周报入口；
/// 免费用户点入口走会员引导；features 关闭时整卡隐藏。
class _DiabetesHomeCard extends ConsumerWidget {
  const _DiabetesHomeCard({required this.dayCarbs, required this.isToday});

  final double dayCarbs;
  final bool isToday;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(diabetesFeatureProvider)) {
      return const SizedBox.shrink();
    }
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final bool canUsePremium = ref.watch(membershipProvider).canUsePremium;
    final bool active = ref.watch(diabetesActiveProvider);
    final double budget = ref.watch(carbBudgetProvider);
    final bool over = active && dayCarbs > budget;
    final double ratio = budget <= 0 ? 0 : dayCarbs / budget;

    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: SectionCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(Icons.monitor_heart_outlined, color: scheme.primary),
                const SizedBox(width: 8),
                Text(
                  '糖尿病管理',
                  style: theme.textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
                if (!canUsePremium) ...<Widget>[
                  const SizedBox(width: 8),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      color: scheme.primary.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      '会员',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: scheme.primary,
                      ),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 10),
            if (active) ...<Widget>[
              Text(
                '${isToday ? '今日' : '当日'}碳水 '
                '${NutritionCalc.formatNumber(dayCarbs)} / '
                '${NutritionCalc.formatNumber(budget)} g'
                '${over ? ' · 已超预算 ${NutritionCalc.formatNumber(dayCarbs - budget)} g' : ''}',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: over ? AppColors.overTarget : null,
                ),
              ),
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: LinearProgressIndicator(
                  value: ratio.clamp(0, 1).toDouble(),
                  minHeight: 10,
                  backgroundColor: scheme.surfaceContainerHighest,
                  color: over ? AppColors.overTarget : AppColors.carbs,
                ),
              ),
              if (over) ...<Widget>[
                const SizedBox(height: 8),
                const Text(
                  '碳水已超今日预算，下一餐可留意主食份量与搭配。',
                  style: TextStyle(
                    fontSize: 13,
                    color: AppColors.overTarget,
                  ),
                ),
              ],
            ] else
              Text(
                canUsePremium
                    ? '在「设置 → 糖尿病管理」开启后，这里显示每日碳水预算进度。'
                    : '碳水预算、高 GI 提示、血糖记录与周报为会员功能。',
                style: TextStyle(
                  fontSize: 13.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            const SizedBox(height: 12),
            Row(
              children: <Widget>[
                if (ref.watch(glucoseFeatureProvider)) ...<Widget>[
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () {
                        if (!canUsePremium) {
                          showMembershipUpsell(context, featureName: '血糖记录');
                          return;
                        }
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (BuildContext context) =>
                                const GlucoseScreen(),
                          ),
                        );
                      },
                      icon: const Icon(Icons.water_drop_outlined, size: 18),
                      label: const Text('血糖'),
                    ),
                  ),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () {
                      if (!canUsePremium) {
                        showMembershipUpsell(context, featureName: '周报');
                        return;
                      }
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (BuildContext context) =>
                              const WeeklyReportScreen(),
                        ),
                      );
                    },
                    icon: const Icon(Icons.summarize_outlined, size: 18),
                    label: const Text('周报'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              AppConstants.diabetesDisclaimer,
              style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}
