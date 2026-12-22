import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/constants/app_constants.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/nutrition_calc.dart';
import '../../models/diabetes_models.dart';
import '../../models/meal_models.dart';
import '../../providers.dart';
import '../../services/vision_nutrition_service.dart';
import '../widgets/entry_widgets.dart';

/// 识餐结果页：大字汇总、份量倍率、增删改菜品、一句话重算、保存到今日。
class MealResultScreen extends ConsumerStatefulWidget {
  const MealResultScreen({
    super.key,
    required this.initialResult,
    required this.imageBytes,
    required this.imageMimeType,
    required this.mealType,
    required this.note,
    required this.engineName,
    this.capturedAt,
    this.manual = false,
  });

  final AnalysisResult initialResult;
  final Uint8List imageBytes;
  final String imageMimeType;
  final MealType mealType;
  final String note;
  final String engineName;

  /// 拍照时间（记录时间以此为准，而非保存时间）；手动记餐为进入时间。
  final DateTime? capturedAt;

  /// 手动记餐：无图、空菜品起步，可增删改后保存。
  final bool manual;

  @override
  ConsumerState<MealResultScreen> createState() => _MealResultScreenState();
}

class _MealResultScreenState extends ConsumerState<MealResultScreen> {
  late List<FoodItem> _items;
  late double _confidence;
  late String _healthTip;
  late String _modelNote;
  late bool _isDemo;
  double _scale = 1.0;
  bool _saving = false;
  bool _refining = false;
  final TextEditingController _refineController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _items = List<FoodItem>.from(widget.initialResult.items);
    _confidence = widget.initialResult.confidence;
    _healthTip = widget.initialResult.healthTip;
    _modelNote = widget.initialResult.note;
    _isDemo = widget.initialResult.isDemo;
  }

  @override
  void dispose() {
    _refineController.dispose();
    super.dispose();
  }

  MacroTotals get _totals => MacroTotals.fromItems(_items);

  bool get _isDemoActive => _isDemo || widget.engineName == 'demo';

  String get _engineLabel {
    switch (widget.engineName) {
      case 'gemini':
        return 'Gemini';
      case 'openai':
        return 'OpenAI';
      case 'supabase-proxy':
        return 'Supabase 代理';
      case 'server':
        return '拍卡记服务器';
      case 'manual':
        return '手动记录';
      case 'demo':
        return '演示模式';
      default:
        return widget.engineName.isEmpty ? 'AI 估算' : widget.engineName;
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  void _setScale(double next) {
    if (next <= 0 || next == _scale) return;
    final double ratio = next / _scale;
    setState(() {
      _items = _items.map((FoodItem item) => item.scaled(ratio)).toList();
      _scale = next;
    });
  }

  Future<void> _refine() async {
    final String instruction = _refineController.text.trim();
    if (instruction.isEmpty) {
      _showMessage('先输入一句补充，例如「米饭只吃了一半」');
      return;
    }
    if (_refining) return;
    FocusScope.of(context).unfocus();
    setState(() => _refining = true);

    try {
      final VisionNutritionService service = ref.read(visionServiceProvider);
      final AnalysisResult previous = AnalysisResult(
        items: _items,
        confidence: _confidence,
        healthTip: _healthTip,
        note: _modelNote,
        isDemo: _isDemo,
        engine: widget.engineName,
      );
      final AnalysisResult result = await service.refine(
        previous: previous,
        instruction: instruction,
        imageBytes: widget.imageBytes,
        mimeType: widget.imageMimeType,
        mealType: widget.mealType,
        note: widget.note.isEmpty ? null : widget.note,
      );
      if (!mounted) return;
      setState(() {
        _items = List<FoodItem>.from(result.items);
        _confidence = result.confidence;
        _healthTip = result.healthTip;
        _modelNote = result.note;
        _isDemo = result.isDemo;
        _scale = 1.0;
        _refining = false;
      });
      _refineController.clear();
      _showMessage('已按你的补充重新估算');
    } on VisionServiceException catch (error) {
      if (!mounted) return;
      setState(() => _refining = false);
      _showMessage(error.message);
    } catch (error) {
      if (!mounted) return;
      setState(() => _refining = false);
      _showMessage('重新估算失败：$error');
    }
  }

  Future<void> _editItem(int index) async {
    final FoodItem? edited = await showDialog<FoodItem>(
      context: context,
      builder: (BuildContext context) => _FoodItemEditorDialog(
        title: '编辑菜品',
        initial: _items[index],
      ),
    );
    if (edited == null || !mounted) return;
    setState(() {
      _items = <FoodItem>[..._items]..[index] = edited;
    });
  }

  Future<void> _addItem() async {
    final FoodItem? created = await showDialog<FoodItem>(
      context: context,
      builder: (BuildContext context) => _FoodItemEditorDialog(
        title: '添加菜品',
        initial: FoodItem(
          id: generateLocalId('i'),
          name: '',
          portionGrams: 100,
          calories: 0,
          protein: 0,
          carbs: 0,
          fat: 0,
        ),
      ),
    );
    if (created == null || !mounted) return;
    setState(() {
      _items = <FoodItem>[..._items, created];
    });
  }

  void _removeItem(int index) {
    setState(() {
      _items = <FoodItem>[..._items]..removeAt(index);
    });
  }

  Future<void> _save() async {
    if (_items.isEmpty || _saving) return;
    setState(() => _saving = true);

    final AnalysisResult result = AnalysisResult(
      items: _items,
      confidence: _confidence,
      healthTip: _healthTip,
      note: _modelNote,
      isDemo: _isDemoActive,
      engine: widget.engineName,
    );
    MealEntry entry = MealEntry.fromAnalysis(
      result: result,
      mealType: widget.mealType,
      note: widget.note,
      createdAt: widget.capturedAt ?? DateTime.now(),
    );

    String? imagePath;
    try {
      if (widget.imageBytes.isEmpty) {
        throw StateError('无图片，跳过图片保存');
      }
      final Directory documents = await getApplicationDocumentsDirectory();
      final Directory imageDir = Directory('${documents.path}/meal_images');
      if (!await imageDir.exists()) {
        await imageDir.create(recursive: true);
      }
      final File file = File('${imageDir.path}/${entry.id}.jpg');
      await file.writeAsBytes(widget.imageBytes, flush: true);
      imagePath = file.path;
    } catch (_) {
      imagePath = null;
    }

    if (imagePath != null) {
      entry = entry.copyWith(imagePath: imagePath);
    }

    try {
      await ref.read(entriesProvider.notifier).addEntry(entry);
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      _showMessage('保存失败：$error');
      return;
    }

    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final MacroTotals totals = _totals;

    return PopScope(
      canPop: !_saving && !_refining,
      child: Scaffold(
        appBar: AppBar(
          title: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(widget.manual ? '手动记一餐' : '估算结果'),
              if (_isDemoActive) ...<Widget>[
                const SizedBox(width: 8),
                const DemoBadge(),
              ],
            ],
          ),
          actions: <Widget>[
            Padding(
              padding: const EdgeInsets.only(right: 14),
              child: Center(
                child: Text(
                  _engineLabel,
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
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
          children: <Widget>[
            if (widget.imageBytes.isNotEmpty)
              ClipRRect(
                borderRadius: BorderRadius.circular(20),
                child: Stack(
                  children: <Widget>[
                    Image.memory(
                      widget.imageBytes,
                      height: 150,
                      width: double.infinity,
                      fit: BoxFit.cover,
                      gaplessPlayback: true,
                    ),
                    Positioned(
                      left: 10,
                      bottom: 10,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.55),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          '${widget.mealType.emoji} ${widget.mealType.label}',
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                    if (_isDemoActive)
                      const Positioned(
                        right: 10,
                        top: 10,
                        child: DemoBadge(),
                      ),
                  ],
                ),
              ),
            if (widget.imageBytes.isNotEmpty) const SizedBox(height: 14),
            SectionCard(
              padding: const EdgeInsets.fromLTRB(16, 18, 16, 18),
              child: Column(
                children: <Widget>[
                  Text(
                    '这一餐估算',
                    style: TextStyle(
                      fontSize: 13,
                      color: scheme.onSurfaceVariant,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: <Widget>[
                      Text(
                        NutritionCalc.formatNumber(totals.calories),
                        style: theme.textTheme.headlineLarge?.copyWith(
                          fontSize: 48,
                          fontWeight: FontWeight.w800,
                          color: AppColors.calories,
                          height: 1.05,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '千卡',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: _MacroColumn(
                          label: '蛋白质',
                          value: totals.protein,
                          color: AppColors.protein,
                        ),
                      ),
                      Container(
                        width: 1,
                        height: 34,
                        color: scheme.outlineVariant.withValues(alpha: 0.5),
                      ),
                      Expanded(
                        child: _MacroColumn(
                          label: '碳水',
                          value: totals.carbs,
                          color: AppColors.carbs,
                        ),
                      ),
                      Container(
                        width: 1,
                        height: 34,
                        color: scheme.outlineVariant.withValues(alpha: 0.5),
                      ),
                      Expanded(
                        child: _MacroColumn(
                          label: '脂肪',
                          value: totals.fat,
                          color: AppColors.fat,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (!widget.manual) ...<Widget>[
              const SizedBox(height: 12),
              _ConfidenceBanner(
                confidence: _confidence,
                isDemo: _isDemoActive,
              ),
            ],
            if (_healthTip.isNotEmpty) ...<Widget>[
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(13),
                decoration: BoxDecoration(
                  color: AppColors.success.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    const Icon(
                      Icons.lightbulb_outline_rounded,
                      size: 19,
                      color: AppColors.success,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _healthTip,
                        style: const TextStyle(
                          fontSize: 13.5,
                          height: 1.45,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            if (widget.note.isNotEmpty) ...<Widget>[
              const SizedBox(height: 10),
              Text(
                '我的补充：${widget.note}',
                style: TextStyle(
                  fontSize: 12.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
            if (_modelNote.isNotEmpty) ...<Widget>[
              const SizedBox(height: 6),
              Text(
                _modelNote,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.45,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
            const SizedBox(height: 14),
            SectionCard(
              title: '份量倍率',
              trailing: Text(
                '当前 ${_scale == _scale.roundToDouble() ? '${_scale.toInt()}x' : '${_scale}x'}',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  SizedBox(
                    width: double.infinity,
                    child: SegmentedButton<double>(
                      showSelectedIcon: false,
                      segments: AppConstants.portionScales
                          .map(
                            (double factor) => ButtonSegment<double>(
                              value: factor,
                              label: Text(
                                factor == factor.roundToDouble()
                                    ? '${factor.toInt()}x'
                                    : '${factor}x',
                              ),
                            ),
                          )
                          .toList(),
                      selected: <double>{_scale},
                      onSelectionChanged: (Set<double> selection) {
                        _setScale(selection.first);
                      },
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '切换倍率会同步缩放全部菜品；也可以单独增删或修改菜品。',
                    style: TextStyle(
                      fontSize: 12,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    '菜品明细（${_items.length}）',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                TextButton.icon(
                  onPressed: _refining ? null : _addItem,
                  icon: const Icon(Icons.add_rounded, size: 19),
                  label: const Text('添加菜品'),
                ),
              ],
            ),
            const SizedBox(height: 4),
            if (_items.isEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: scheme.outlineVariant.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Text(
                  widget.manual
                      ? '还没有菜品，点击「添加菜品」逐项录入后保存。'
                      : '菜品已清空，可以点击「添加菜品」手动录入，或在下方让 AI 重新估算。',
                  style: TextStyle(
                    fontSize: 13,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            for (var i = 0; i < _items.length; i++)
              _FoodItemTile(
                item: _items[i],
                onEdit: () => _editItem(i),
                onDelete: () => _removeItem(i),
              ),
            if (!widget.manual) ...<Widget>[
              const SizedBox(height: 16),
              SectionCard(
                title: '一句话重新估算',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    TextField(
                      controller: _refineController,
                      enabled: !_refining,
                      maxLength: 60,
                      maxLines: 1,
                      textInputAction: TextInputAction.done,
                      decoration: const InputDecoration(
                        hintText: '例如：米饭只吃了一半、不要油、加一份青菜…',
                        prefixIcon: Icon(Icons.chat_bubble_outline_rounded),
                        counterText: '',
                      ),
                    ),
                    const SizedBox(height: 10),
                    FilledButton.tonalIcon(
                      onPressed: _refining ? null : _refine,
                      icon: _refining
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.refresh_rounded),
                      label: Text(_refining ? '重新估算中…' : '让 AI 重新估算'),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(48),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 16),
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
        bottomNavigationBar: SafeArea(
          minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: FilledButton.icon(
            onPressed: (_items.isEmpty || _saving) ? null : _save,
            icon: _saving
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.check_circle_rounded),
            label: Text(
              _saving
                  ? '保存中…'
                  : '保存到今日 · ${NutritionCalc.formatNumber(totals.calories)} 千卡',
            ),
          ),
        ),
      ),
    );
  }
}

class _MacroColumn extends StatelessWidget {
  const _MacroColumn({
    required this.label,
    required this.value,
    required this.color,
  });

  final String label;
  final double value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Column(
      children: <Widget>[
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                color: scheme.onSurfaceVariant,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            '${NutritionCalc.formatNumber(value)} g',
            style: TextStyle(
              fontSize: 19,
              fontWeight: FontWeight.w800,
              color: color,
            ),
          ),
        ),
      ],
    );
  }
}

class _ConfidenceBanner extends StatelessWidget {
  const _ConfidenceBanner({required this.confidence, required this.isDemo});

  final double confidence;
  final bool isDemo;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final double percent = (confidence * 100).clamp(0, 100).toDouble();
    final Color color;
    if (confidence >= 0.75) {
      color = AppColors.success;
    } else if (confidence >= 0.55) {
      color = AppColors.warning;
    } else {
      color = AppColors.overTarget;
    }

    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: isDemo
            ? AppColors.demoBadge.withValues(alpha: 0.12)
            : scheme.primary.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.verified_outlined, size: 18, color: color),
              const SizedBox(width: 6),
              Text(
                '置信度 ${percent.round()}%',
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: color,
                ),
              ),
              const Spacer(),
              Text(
                AppConstants.shortDisclaimer,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: (confidence.clamp(0.0, 1.0)).toDouble(),
              minHeight: 6,
              backgroundColor: color.withValues(alpha: 0.15),
              valueColor: AlwaysStoppedAnimation<Color>(color),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            isDemo
                ? '当前为演示模式的内置示例数据。切换为真实识别引擎后，这里会显示 AI 的把握程度。'
                : '照片无法看出隐形油和精确份量，结果可能有偏差；可以直接修改菜品或让我重新估算。',
            style: TextStyle(
              fontSize: 12,
              height: 1.45,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _FoodItemTile extends ConsumerWidget {
  const _FoodItemTile({
    required this.item,
    required this.onEdit,
    required this.onDelete,
  });

  final FoodItem item;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool highGi =
        ref.watch(diabetesActiveProvider) && HighGiFoods.isHighGi(item.name);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
      decoration: BoxDecoration(
        color: Theme.of(context).cardTheme.color,
        borderRadius: BorderRadius.circular(16),
        border:
            Border.all(color: scheme.outlineVariant.withValues(alpha: 0.45)),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Flexible(
                      child: Text(
                        item.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: highGi ? AppColors.overTarget : null,
                        ),
                      ),
                    ),
                    if (item.estimated) ...<Widget>[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.warning.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const Text(
                          '估算',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            color: AppColors.warning,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  '${NutritionCalc.formatNumber(item.portionGrams)} g'
                  ' · 蛋白 ${NutritionCalc.formatNumber(item.protein)} g'
                  ' · 碳水 ${NutritionCalc.formatNumber(item.carbs)} g'
                  ' · 脂肪 ${NutritionCalc.formatNumber(item.fat)} g'
                  '${highGi ? ' · 升糖较快，可留意份量' : ''}',
                  style: TextStyle(
                    fontSize: 12,
                    color:
                        highGi ? AppColors.overTarget : scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: <Widget>[
              Text(
                '${NutritionCalc.formatNumber(item.calories)} 千卡',
                style: const TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  IconButton(
                    onPressed: onEdit,
                    tooltip: '编辑',
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints(
                      minWidth: 32,
                      minHeight: 32,
                    ),
                    padding: EdgeInsets.zero,
                    iconSize: 18,
                    icon: Icon(
                      Icons.edit_outlined,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  IconButton(
                    onPressed: onDelete,
                    tooltip: '删除',
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints(
                      minWidth: 32,
                      minHeight: 32,
                    ),
                    padding: EdgeInsets.zero,
                    iconSize: 18,
                    icon: const Icon(
                      Icons.delete_outline_rounded,
                      color: AppColors.overTarget,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _FoodItemEditorDialog extends StatefulWidget {
  const _FoodItemEditorDialog({required this.title, required this.initial});

  final String title;
  final FoodItem initial;

  @override
  State<_FoodItemEditorDialog> createState() => _FoodItemEditorDialogState();
}

class _FoodItemEditorDialogState extends State<_FoodItemEditorDialog> {
  late final TextEditingController _name;
  late final TextEditingController _grams;
  late final TextEditingController _calories;
  late final TextEditingController _protein;
  late final TextEditingController _carbs;
  late final TextEditingController _fat;

  @override
  void initState() {
    super.initState();
    final FoodItem item = widget.initial;
    _name = TextEditingController(text: item.name);
    _grams = TextEditingController(text: _format(item.portionGrams));
    _calories = TextEditingController(text: _format(item.calories));
    _protein = TextEditingController(text: _format(item.protein));
    _carbs = TextEditingController(text: _format(item.carbs));
    _fat = TextEditingController(text: _format(item.fat));
  }

  @override
  void dispose() {
    _name.dispose();
    _grams.dispose();
    _calories.dispose();
    _protein.dispose();
    _carbs.dispose();
    _fat.dispose();
    super.dispose();
  }

  String _format(double value) {
    if (value == value.roundToDouble()) return value.toInt().toString();
    return value.toStringAsFixed(1);
  }

  double _parse(TextEditingController controller) {
    final double? value = double.tryParse(controller.text.trim());
    if (value == null || value.isNaN || value < 0) return 0;
    return value;
  }

  void _autoCalories() {
    final double protein = _parse(_protein);
    final double carbs = _parse(_carbs);
    final double fat = _parse(_fat);
    final double calories = (protein * 4 + carbs * 4 + fat * 9).roundToDouble();
    setState(() {
      _calories.text = calories.toInt().toString();
    });
  }

  void _submit() {
    final String name = _name.text.trim();
    if (name.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请填写菜品名称')),
      );
      return;
    }
    final FoodItem item = widget.initial.copyWith(
      id: widget.initial.id.isEmpty ? generateLocalId('i') : widget.initial.id,
      name: name,
      portionGrams: roundTo(_parse(_grams).clamp(0, 5000), 1),
      calories: roundTo(_parse(_calories).clamp(0, 10000), 0),
      protein: roundTo(_parse(_protein).clamp(0, 1000), 1),
      carbs: roundTo(_parse(_carbs).clamp(0, 1000), 1),
      fat: roundTo(_parse(_fat).clamp(0, 1000), 1),
    );
    Navigator.of(context).pop(item);
  }

  Widget _numberField(TextEditingController controller, String label) {
    return TextField(
      controller: controller,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: <TextInputFormatter>[
        FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
      ],
      decoration: InputDecoration(labelText: label),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            TextField(
              controller: _name,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(labelText: '菜品名称'),
            ),
            const SizedBox(height: 12),
            Row(
              children: <Widget>[
                Expanded(child: _numberField(_grams, '份量 (g)')),
                const SizedBox(width: 10),
                Expanded(child: _numberField(_calories, '热量 (kcal)')),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: <Widget>[
                Expanded(child: _numberField(_protein, '蛋白质 (g)')),
                const SizedBox(width: 8),
                Expanded(child: _numberField(_carbs, '碳水 (g)')),
                const SizedBox(width: 8),
                Expanded(child: _numberField(_fat, '脂肪 (g)')),
              ],
            ),
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: _autoCalories,
                child: const Text('按 4/4/9 估算热量'),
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
          child: const Text('确定'),
        ),
      ],
    );
  }
}
