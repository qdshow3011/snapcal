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

/// 血糖页：手动录入（空腹/餐后/随机，mmol/L）、近 7 日曲线、列表、
/// 与同日餐食碳水对照。
class GlucoseScreen extends ConsumerStatefulWidget {
  const GlucoseScreen({super.key});

  @override
  ConsumerState<GlucoseScreen> createState() => _GlucoseScreenState();
}

class _GlucoseScreenState extends ConsumerState<GlucoseScreen> {
  DateTime _selectedDay = dateOnly(DateTime.now());

  Future<void> _addGlucose() async {
    final GlucoseEntry? entry = await showDialog<GlucoseEntry>(
      context: context,
      builder: (BuildContext context) => const _GlucoseEntryDialog(),
    );
    if (entry == null || !mounted) return;
    try {
      await ref.read(glucoseProvider.notifier).addEntry(entry);
      if (mounted) {
        setState(() => _selectedDay = dateOnly(entry.measuredAt));
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('已记录血糖')),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('保存失败：$error')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final List<GlucoseEntry> all = ref.watch(glucoseProvider);
    final DateTime today = dateOnly(DateTime.now());
    final List<DateTime> week = recentDays(today, count: 7);
    final List<GlucoseEntry> weekEntries = all
        .where((entry) => !dateOnly(entry.measuredAt).isBefore(week.first))
        .toList()
      ..sort((a, b) => a.measuredAt.compareTo(b.measuredAt));
    final List<GlucoseEntry> dayEntries = all
        .where((entry) => isSameDay(entry.measuredAt, _selectedDay))
        .toList()
      ..sort((a, b) => a.measuredAt.compareTo(b.measuredAt));
    final List<MealEntry> dayMeals =
        ref.watch(entriesForDayProvider(_selectedDay));
    final double dayCarbs = dayMeals
        .where((entry) => !entry.isDemo)
        .fold<double>(0, (sum, entry) => sum + entry.totals.carbs);

    return Scaffold(
      appBar: AppBar(title: const Text('血糖记录')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _addGlucose,
        icon: const Icon(Icons.add_rounded),
        label: const Text('记录血糖'),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 110),
        children: <Widget>[
          SectionCard(
            title: '近 7 日血糖曲线（mmol/L）',
            child: weekEntries.isEmpty
                ? Text(
                    '暂无血糖记录，点右下角「记录血糖」添加第一条。',
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      SizedBox(
                        height: 180,
                        width: double.infinity,
                        child: CustomPaint(
                          painter: GlucoseChartPainter(
                            entries: weekEntries,
                            lineColor: scheme.primary,
                            gridColor:
                                scheme.outlineVariant.withValues(alpha: 0.5),
                            labelColor: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 14,
                        children: <Widget>[
                          for (final GlucoseKind kind in GlucoseKind.values)
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Container(
                                  width: 10,
                                  height: 10,
                                  decoration: BoxDecoration(
                                    color: glucoseKindColor(kind),
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 5),
                                Text(kind.label,
                                    style: const TextStyle(fontSize: 12.5)),
                              ],
                            ),
                        ],
                      ),
                    ],
                  ),
          ),
          const SizedBox(height: 14),
          Row(
            children: <Widget>[
              IconButton(
                onPressed: () => setState(() {
                  _selectedDay = DateTime(
                    _selectedDay.year,
                    _selectedDay.month,
                    _selectedDay.day - 1,
                  );
                }),
                tooltip: '前一天',
                icon: const Icon(Icons.chevron_left_rounded),
              ),
              Expanded(
                child: Text(
                  relativeDayLabel(_selectedDay, today),
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
              ),
              IconButton(
                onPressed: isSameDay(_selectedDay, today)
                    ? null
                    : () => setState(() {
                          _selectedDay = DateTime(
                            _selectedDay.year,
                            _selectedDay.month,
                            _selectedDay.day + 1,
                          );
                        }),
                tooltip: '后一天',
                icon: const Icon(Icons.chevron_right_rounded),
              ),
            ],
          ),
          SectionCard(
            title: '当日对照',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '当日餐食碳水合计 ${NutritionCalc.formatNumber(dayCarbs)} g'
                  '（${dayMeals.where((e) => !e.isDemo).length} 餐）',
                  style: const TextStyle(fontSize: 14),
                ),
                const SizedBox(height: 8),
                if (dayMeals.isEmpty)
                  Text(
                    '当日暂无餐食记录。',
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  )
                else
                  for (final MealEntry meal in dayMeals)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Row(
                        children: <Widget>[
                          Text(meal.mealType.emoji),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '${formatTime(meal.createdAt)} ${meal.summaryTitle}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          Text(
                            '碳水 ${NutritionCalc.formatNumber(meal.totals.carbs)} g',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: HighGiFoods.entryHasHighGi(meal)
                                  ? AppColors.overTarget
                                  : null,
                            ),
                          ),
                        ],
                      ),
                    ),
                const Divider(height: 20),
                if (dayEntries.isEmpty)
                  Text(
                    '当日暂无血糖记录。',
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  )
                else
                  for (final GlucoseEntry entry in dayEntries)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Container(
                        width: 12,
                        height: 12,
                        decoration: BoxDecoration(
                          color: glucoseKindColor(entry.kind),
                          shape: BoxShape.circle,
                        ),
                      ),
                      title: Text(
                        '${entry.valueMmol.toStringAsFixed(1)} mmol/L · ${entry.kind.label}',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      subtitle: Text(
                        '${formatTime(entry.measuredAt)}'
                        '${entry.note.isEmpty ? '' : ' · ${entry.note}'}',
                      ),
                      trailing: IconButton(
                        tooltip: '删除',
                        icon: const Icon(Icons.delete_outline_rounded),
                        onPressed: () async {
                          final bool confirmed = await showConfirmDialog(
                            context,
                            title: '删除这条血糖记录？',
                            message: '删除后无法恢复（将同步到服务器）。',
                          );
                          if (confirmed) {
                            await ref
                                .read(glucoseProvider.notifier)
                                .deleteEntry(entry.id);
                          }
                        },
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

Color glucoseKindColor(GlucoseKind kind) {
  switch (kind) {
    case GlucoseKind.fasting:
      return AppColors.protein;
    case GlucoseKind.postmeal:
      return AppColors.warning;
    case GlucoseKind.random:
      return AppColors.fat;
  }
}

/// 血糖曲线自绘（不引入图表依赖）。
class GlucoseChartPainter extends CustomPainter {
  GlucoseChartPainter({
    required this.entries,
    required this.lineColor,
    required this.gridColor,
    required this.labelColor,
  });

  /// 时间正序。
  final List<GlucoseEntry> entries;
  final Color lineColor;
  final Color gridColor;
  final Color labelColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (entries.isEmpty) return;
    const double leftPad = 34;
    const double rightPad = 10;
    const double topPad = 14;
    const double bottomPad = 22;
    final double width = size.width - leftPad - rightPad;
    final double height = size.height - topPad - bottomPad;
    if (width <= 0 || height <= 0) return;

    final List<double> values =
        entries.map((entry) => entry.valueMmol).toList();
    double minValue = values.reduce(math.min);
    double maxValue = values.reduce(math.max);
    if (maxValue - minValue < 2) {
      final double mid = (maxValue + minValue) / 2;
      minValue = math.max(0, mid - 1);
      maxValue = mid + 1;
    } else {
      final double pad = (maxValue - minValue) * 0.15;
      minValue = math.max(0, minValue - pad);
      maxValue += pad;
    }

    final int startMs = entries.first.measuredAt.millisecondsSinceEpoch;
    int endMs = entries.last.measuredAt.millisecondsSinceEpoch;
    if (endMs == startMs) endMs = startMs + 3600000;

    Offset pointFor(GlucoseEntry entry) {
      final double x = leftPad +
          (entry.measuredAt.millisecondsSinceEpoch - startMs) /
              (endMs - startMs) *
              width;
      final double y = topPad +
          (1 - (entry.valueMmol - minValue) / (maxValue - minValue)) * height;
      return Offset(x, y);
    }

    final Paint gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    for (int i = 0; i <= 3; i++) {
      final double y = topPad + height * i / 3;
      canvas.drawLine(
        Offset(leftPad, y),
        Offset(leftPad + width, y),
        gridPaint,
      );
      final double value = maxValue - (maxValue - minValue) * i / 3;
      _drawText(
        canvas,
        value.toStringAsFixed(1),
        Offset(0, y - 7),
        labelColor,
        10.5,
      );
    }

    if (entries.length > 1) {
      final Path path = Path();
      for (int i = 0; i < entries.length; i++) {
        final Offset point = pointFor(entries[i]);
        if (i == 0) {
          path.moveTo(point.dx, point.dy);
        } else {
          path.lineTo(point.dx, point.dy);
        }
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = lineColor
          ..strokeWidth = 2.2
          ..style = PaintingStyle.stroke
          ..strokeJoin = StrokeJoin.round,
      );
    }

    for (final GlucoseEntry entry in entries) {
      final Offset point = pointFor(entry);
      canvas.drawCircle(
        point,
        4.5,
        Paint()..color = glucoseKindColor(entry.kind),
      );
      canvas.drawCircle(
        point,
        4.5,
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4,
      );
    }

    _drawText(
      canvas,
      formatDateCn(entries.first.measuredAt),
      Offset(leftPad, topPad + height + 5),
      labelColor,
      10.5,
    );
    final String lastLabel = formatDateCn(entries.last.measuredAt);
    _drawText(
      canvas,
      lastLabel,
      Offset(leftPad + width - 42, topPad + height + 5),
      labelColor,
      10.5,
    );
  }

  void _drawText(
    Canvas canvas,
    String text,
    Offset offset,
    Color color,
    double fontSize,
  ) {
    final TextPainter painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(color: color, fontSize: fontSize),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    painter.paint(canvas, offset);
  }

  @override
  bool shouldRepaint(GlucoseChartPainter oldDelegate) {
    return oldDelegate.entries != entries || oldDelegate.lineColor != lineColor;
  }
}

class _GlucoseEntryDialog extends StatefulWidget {
  const _GlucoseEntryDialog();

  @override
  State<_GlucoseEntryDialog> createState() => _GlucoseEntryDialogState();
}

class _GlucoseEntryDialogState extends State<_GlucoseEntryDialog> {
  final TextEditingController _valueCtrl = TextEditingController();
  final TextEditingController _noteCtrl = TextEditingController();
  GlucoseKind _kind = GlucoseKind.fasting;
  DateTime _measuredAt = DateTime.now();
  String? _error;

  @override
  void dispose() {
    _valueCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickDateTime() async {
    final DateTime? date = await showDatePicker(
      context: context,
      initialDate: _measuredAt,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
    );
    if (date == null || !mounted) return;
    final TimeOfDay? time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_measuredAt),
    );
    if (time == null || !mounted) return;
    setState(() {
      _measuredAt = DateTime(
        date.year,
        date.month,
        date.day,
        time.hour,
        time.minute,
      );
    });
  }

  void _submit() {
    final double? value = double.tryParse(_valueCtrl.text.trim());
    if (value == null || value <= 0 || value > 50) {
      setState(() => _error = '请填写 0–50 之间的血糖值（mmol/L）');
      return;
    }
    Navigator.of(context).pop(
      GlucoseEntry(
        id: generateLocalId('g'),
        valueMmol: roundTo(value, 1),
        kind: _kind,
        measuredAt: _measuredAt,
        note: _noteCtrl.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('记录血糖'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            TextField(
              controller: _valueCtrl,
              autofocus: true,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                labelText: '血糖值',
                suffixText: 'mmol/L',
                errorText: _error,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 14),
            SegmentedButton<GlucoseKind>(
              showSelectedIcon: false,
              segments: GlucoseKind.values
                  .map(
                    (GlucoseKind kind) => ButtonSegment<GlucoseKind>(
                      value: kind,
                      label: Text(kind.label),
                    ),
                  )
                  .toList(),
              selected: <GlucoseKind>{_kind},
              onSelectionChanged: (Set<GlucoseKind> selection) {
                setState(() => _kind = selection.first);
              },
            ),
            const SizedBox(height: 8),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.schedule_rounded),
              title: Text(
                '${formatFullDate(_measuredAt)} ${formatTime(_measuredAt)}',
              ),
              trailing: const Icon(Icons.edit_outlined, size: 18),
              onTap: _pickDateTime,
            ),
            TextField(
              controller: _noteCtrl,
              maxLength: 100,
              decoration: const InputDecoration(
                labelText: '备注（可选）',
                border: OutlineInputBorder(),
              ),
            ),
            Text(
              AppConstants.diabetesDisclaimer,
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(minimumSize: const Size(88, 44)),
          onPressed: _submit,
          child: const Text('保存'),
        ),
      ],
    );
  }
}
