import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../models/app_settings.dart';
import '../../models/meal_models.dart';
import '../../providers.dart';
import '../../services/image_preprocess_service.dart';
import '../../services/vision_nutrition_service.dart';
import '../membership/membership_screen.dart';
import '../result/meal_result_screen.dart';

/// 拍照 / 选图页：选择图片、补充一句话上下文、压图预览、骨架屏等待识别。
class CaptureScreen extends ConsumerStatefulWidget {
  const CaptureScreen({super.key});

  @override
  ConsumerState<CaptureScreen> createState() => _CaptureScreenState();
}

class _CaptureScreenState extends ConsumerState<CaptureScreen> {
  final ImagePreprocessService _imageService = ImagePreprocessService();
  final TextEditingController _noteController = TextEditingController();
  final Set<String> _selectedNotes = <String>{};

  ProcessedImage? _image;
  DateTime? _capturedAt;
  MealType _mealType = MealType.forTime(DateTime.now());
  bool _picking = false;
  bool _analyzing = false;
  String _statusText = '';
  int _statusStep = 0;
  Timer? _statusTimer;

  static const List<String> _statusSteps = <String>[
    '正在压缩并上传图片…',
    '正在理解图片内容…',
    '正在拆分菜品与估算份量…',
    '正在估算中餐烹调油…',
    '正在汇总热量与营养素…',
  ];

  @override
  void dispose() {
    _statusTimer?.cancel();
    _noteController.dispose();
    super.dispose();
  }

  String get _combinedNote {
    final List<String> parts = <String>[..._selectedNotes];
    final String custom = _noteController.text.trim();
    if (custom.isNotEmpty) parts.add(custom);
    return parts.join('；');
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _pickImage({required bool fromCamera}) async {
    if (_picking || _analyzing) return;
    setState(() => _picking = true);
    try {
      final ProcessedImage? image = fromCamera
          ? await _imageService.pickFromCamera()
          : await _imageService.pickFromGallery();
      if (!mounted) return;
      if (image != null) {
        setState(() {
          _image = image;
          _capturedAt = DateTime.now();
        });
      }
    } on ImagePreprocessException catch (error) {
      _showMessage(error.message);
    } catch (_) {
      _showMessage(
        fromCamera ? '无法打开相机，请检查相机权限后重试。' : '无法选择照片，请检查相册权限后重试。',
      );
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  void _startStatusTicker() {
    _statusTimer?.cancel();
    _statusStep = 0;
    _statusText = _statusSteps.first;
    _statusTimer =
        Timer.periodic(const Duration(milliseconds: 1300), (Timer timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_statusStep >= _statusSteps.length - 1) return;
      setState(() {
        _statusStep += 1;
        _statusText = _statusSteps[_statusStep];
      });
    });
  }

  void _stopStatusTicker() {
    _statusTimer?.cancel();
    _statusTimer = null;
  }

  /// 非演示引擎首次识别前征求 AI 数据发送同意（记住选择）。
  Future<bool> _ensureAiConsent() async {
    final AppSettings settings = ref.read(settingsProvider);
    if (settings.engine == RecognitionEngine.demo || settings.aiConsentGiven) {
      return true;
    }
    final bool? agreed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          title: const Text('发送照片给 AI 识别？'),
          content: Text(
            '识别需要把压缩后的餐食照片与补充文字发送给'
            '「${settings.engine.label}」进行 AI 估算。\n\n'
            '${settings.engine.dataDestination}。\n\n'
            '不同意也可以改用演示模式或手动记餐。',
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('不同意'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(minimumSize: const Size(88, 44)),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('同意并识别'),
            ),
          ],
        );
      },
    );
    if (agreed != true) return false;
    try {
      await ref.read(settingsProvider.notifier).setAiConsentGiven();
    } catch (_) {
      // 同意状态保存失败不阻断本次识别，下次会再询问。
    }
    return true;
  }

  Future<void> _openManualEntry() async {
    if (_analyzing) return;
    FocusScope.of(context).unfocus();
    final bool? saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (BuildContext context) => MealResultScreen(
          initialResult: const AnalysisResult(
            items: <FoodItem>[],
            confidence: 1,
            healthTip: '',
            engine: 'manual',
          ),
          imageBytes: Uint8List(0),
          imageMimeType: 'image/jpeg',
          mealType: _mealType,
          note: _combinedNote,
          engineName: 'manual',
          capturedAt: DateTime.now(),
          manual: true,
        ),
      ),
    );
    if (!mounted) return;
    if (saved == true) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已保存到今日记录')),
      );
      Navigator.of(context).pop(true);
    }
  }

  Future<void> _startAnalysis() async {
    final ProcessedImage? image = _image;
    if (image == null || _analyzing) return;
    FocusScope.of(context).unfocus();
    if (!await _ensureAiConsent()) return;
    if (!mounted) return;
    final String note = _combinedNote;
    final MealType mealType = _mealType;

    setState(() {
      _analyzing = true;
      _statusStep = 0;
      _statusText = _statusSteps.first;
    });
    _startStatusTicker();

    try {
      final VisionNutritionService service = ref.read(visionServiceProvider);
      final AnalysisResult result = await service.analyze(
        imageBytes: image.bytes,
        mimeType: image.mimeType,
        mealType: mealType,
        note: note.isEmpty ? null : note,
      );
      if (!mounted) return;
      _stopStatusTicker();
      final bool? saved = await Navigator.of(context).push<bool>(
        MaterialPageRoute<bool>(
          builder: (BuildContext context) => MealResultScreen(
            initialResult: result,
            imageBytes: image.bytes,
            imageMimeType: image.mimeType,
            mealType: mealType,
            note: note,
            engineName: service.engineName,
            capturedAt: _capturedAt ?? DateTime.now(),
          ),
        ),
      );
      if (!mounted) return;
      setState(() => _analyzing = false);
      if (saved == true) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('已保存到今日记录')),
        );
        Navigator.of(context).pop(true);
      }
    } on VisionServiceException catch (error) {
      if (!mounted) return;
      _stopStatusTicker();
      setState(() => _analyzing = false);
      await _showErrorDialog(error.message);
    } catch (error) {
      if (!mounted) return;
      _stopStatusTicker();
      setState(() => _analyzing = false);
      await _showErrorDialog('识别失败：$error');
    }
  }

  Future<void> _showErrorDialog(String message) {
    final bool quotaExceeded =
        message.contains('次数已用完') || message.contains('配额');
    final bool billingEnabled =
        ref.read(membershipProvider).billingEnabled == true;
    return showDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          title: const Text('识别失败'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(message),
              const SizedBox(height: 12),
              Text(
                '可以到「设置 → 识别引擎」检查 API Key 或引擎配置，也可以切换为演示模式先体验完整流程。',
                style: TextStyle(
                  fontSize: 13,
                  color: Theme.of(dialogContext).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          actions: <Widget>[
            if (quotaExceeded)
              TextButton(
                onPressed: () {
                  Navigator.of(dialogContext).pop();
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (BuildContext context) =>
                          const MembershipScreen(),
                    ),
                  );
                },
                child: Text(billingEnabled ? '去开通会员' : '查看会员中心'),
              ),
            FilledButton(
              style: FilledButton.styleFrom(
                minimumSize: const Size(88, 44),
              ),
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('知道了'),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool analyzing = _analyzing && _image != null;
    return PopScope(
      canPop: !_analyzing,
      child: Scaffold(
        appBar: AppBar(
          title: Text(analyzing ? '正在识别' : '记一餐'),
        ),
        body: SafeArea(
          bottom: false,
          child: analyzing
              ? _AnalyzingView(
                  image: _image!,
                  statusText: _statusText,
                  step: _statusStep,
                  totalSteps: _statusSteps.length,
                )
              : _buildForm(context),
        ),
        bottomNavigationBar: analyzing ? null : _buildBottomBar(context),
      ),
    );
  }

  Widget _buildBottomBar(BuildContext context) {
    final bool enabled = _image != null && !_picking;
    return SafeArea(
      minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          FilledButton.icon(
            onPressed: enabled ? _startAnalysis : null,
            icon: const Icon(Icons.auto_awesome_rounded),
            label: const Text('开始识别'),
          ),
          TextButton.icon(
            onPressed: _picking ? null : _openManualEntry,
            icon: const Icon(Icons.edit_note_rounded, size: 19),
            label: const Text('手动记一餐'),
          ),
          if (_image == null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                '请先拍照或选择一张餐食照片',
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildForm(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: <Widget>[
        if (_image == null)
          _PickArea(
            picking: _picking,
            onCamera: () => _pickImage(fromCamera: true),
            onGallery: () => _pickImage(fromCamera: false),
          )
        else
          _ImagePreview(
            image: _image!,
            picking: _picking,
            onCamera: () => _pickImage(fromCamera: true),
            onGallery: () => _pickImage(fromCamera: false),
            onClear: () => setState(() {
              _image = null;
              _capturedAt = null;
            }),
          ),
        const SizedBox(height: 22),
        Text(
          '餐次',
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 10),
        SegmentedButton<MealType>(
          showSelectedIcon: false,
          segments: MealType.values
              .map(
                (MealType type) => ButtonSegment<MealType>(
                  value: type,
                  label: Text(type.label),
                ),
              )
              .toList(),
          selected: <MealType>{_mealType},
          onSelectionChanged: (Set<MealType> selection) {
            setState(() => _mealType = selection.first);
          },
        ),
        const SizedBox(height: 22),
        Row(
          children: <Widget>[
            Text(
              '补一句',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(width: 6),
            Text(
              '（可选，能明显提升中餐估算准确度）',
              style: TextStyle(
                fontSize: 12.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            for (final String tag in AppConstants.quickNotes)
              FilterChip(
                label: Text(tag),
                selected: _selectedNotes.contains(tag),
                onSelected: (bool selected) {
                  setState(() {
                    if (selected) {
                      _selectedNotes.add(tag);
                    } else {
                      _selectedNotes.remove(tag);
                    }
                  });
                },
              ),
          ],
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _noteController,
          maxLines: 2,
          maxLength: 60,
          textInputAction: TextInputAction.done,
          decoration: const InputDecoration(
            hintText: '例如：少油、米饭减半、只吃一半、外食重油…',
            prefixIcon: Icon(Icons.edit_note_rounded),
            counterText: '',
          ),
        ),
        const SizedBox(height: 18),
        Text(
          ref
              .watch(
                settingsProvider.select((settings) => settings.engine),
              )
              .dataDestination,
          style: TextStyle(
            fontSize: 12,
            height: 1.5,
            color: scheme.onSurfaceVariant,
          ),
        ),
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
    );
  }
}

class _PickArea extends StatelessWidget {
  const _PickArea({
    required this.picking,
    required this.onCamera,
    required this.onGallery,
  });

  final bool picking;
  final VoidCallback onCamera;
  final VoidCallback onGallery;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 28, 20, 20),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            scheme.primary.withValues(alpha: 0.14),
            scheme.primary.withValues(alpha: 0.03),
          ],
        ),
        border: Border.all(
          color: scheme.primary.withValues(alpha: 0.22),
        ),
      ),
      child: Column(
        children: <Widget>[
          Container(
            width: 76,
            height: 76,
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.15),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.photo_camera_back_rounded,
              size: 38,
              color: scheme.primary,
            ),
          ),
          const SizedBox(height: 14),
          Text(
            '拍一张餐盘照片',
            style: theme.textTheme.titleLarge?.copyWith(fontSize: 19),
          ),
          const SizedBox(height: 6),
          Text(
            '自动压缩到 1024px 以内再上传，省流量也更快；\n也可以从相册选择已有照片。',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13,
              height: 1.5,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 18),
          Row(
            children: <Widget>[
              Expanded(
                child: FilledButton.icon(
                  onPressed: picking ? null : onCamera,
                  icon: const Icon(Icons.camera_alt_rounded),
                  label: const Text('拍照'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: picking ? null : onGallery,
                  icon: const Icon(Icons.photo_library_outlined),
                  label: const Text('相册'),
                ),
              ),
            ],
          ),
          if (picking)
            const Padding(
              padding: EdgeInsets.only(top: 12),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  SizedBox(width: 8),
                  Text(
                    '正在压缩图片…',
                    style: TextStyle(fontSize: 12.5),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _ImagePreview extends StatelessWidget {
  const _ImagePreview({
    required this.image,
    required this.picking,
    required this.onCamera,
    required this.onGallery,
    required this.onClear,
  });

  final ProcessedImage image;
  final bool picking;
  final VoidCallback onCamera;
  final VoidCallback onGallery;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        ClipRRect(
          borderRadius: BorderRadius.circular(20),
          child: Stack(
            children: <Widget>[
              Image.memory(
                image.bytes,
                height: 230,
                width: double.infinity,
                fit: BoxFit.cover,
                gaplessPlayback: true,
              ),
              Positioned(
                left: 10,
                top: 10,
                child: _ImageChip(
                  icon: Icons.compress_rounded,
                  label: image.width > 0 && image.height > 0
                      ? '${image.width}×${image.height} · ${image.sizeLabel}'
                      : '已压缩 · ${image.sizeLabel}',
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: <Widget>[
            Expanded(
              child: OutlinedButton.icon(
                onPressed: picking ? null : onCamera,
                icon: const Icon(Icons.camera_alt_rounded, size: 20),
                label: const Text('重拍'),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(44),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: picking ? null : onGallery,
                icon: const Icon(Icons.photo_library_outlined, size: 20),
                label: const Text('换一张'),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(44),
                ),
              ),
            ),
            const SizedBox(width: 6),
            IconButton(
              onPressed: picking ? null : onClear,
              tooltip: '清除图片',
              icon: Icon(
                Icons.close_rounded,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _ImageChip extends StatelessWidget {
  const _ImageChip({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 13, color: Colors.white),
          const SizedBox(width: 4),
          Text(
            label,
            style: const TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: Colors.white,
            ),
          ),
        ],
      ),
    );
  }
}

/// 识别中的骨架屏 + 进度反馈。
class _AnalyzingView extends StatefulWidget {
  const _AnalyzingView({
    required this.image,
    required this.statusText,
    required this.step,
    required this.totalSteps,
  });

  final ProcessedImage image;
  final String statusText;
  final int step;
  final int totalSteps;

  @override
  State<_AnalyzingView> createState() => _AnalyzingViewState();
}

class _AnalyzingViewState extends State<_AnalyzingView>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
      lowerBound: 0.45,
      upperBound: 1.0,
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: <Widget>[
        ClipRRect(
          borderRadius: BorderRadius.circular(20),
          child: Stack(
            alignment: Alignment.center,
            children: <Widget>[
              Image.memory(
                widget.image.bytes,
                height: 220,
                width: double.infinity,
                fit: BoxFit.cover,
                gaplessPlayback: true,
              ),
              Positioned.fill(
                child: ColoredBox(color: Colors.black.withValues(alpha: 0.42)),
              ),
              Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  const SizedBox(
                    width: 34,
                    height: 34,
                    child: CircularProgressIndicator(
                      strokeWidth: 3.2,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    widget.statusText,
                    style: const TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      for (var i = 0; i < widget.totalSteps; i++)
                        Container(
                          width: 7,
                          height: 7,
                          margin: const EdgeInsets.symmetric(horizontal: 3),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: i <= widget.step
                                ? Colors.white
                                : Colors.white.withValues(alpha: 0.35),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        Center(
          child: Text(
            '通常 3–8 秒，取决于网络和菜品复杂度',
            style: TextStyle(
              fontSize: 12.5,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
        const SizedBox(height: 18),
        AnimatedBuilder(
          animation: _controller,
          builder: (BuildContext context, Widget? child) {
            return Opacity(opacity: _controller.value, child: child);
          },
          child: Column(
            children: <Widget>[
              const _SkeletonBox(height: 112, radius: 20),
              const SizedBox(height: 12),
              const Row(
                children: <Widget>[
                  Expanded(child: _SkeletonBox(height: 68, radius: 16)),
                  SizedBox(width: 10),
                  Expanded(child: _SkeletonBox(height: 68, radius: 16)),
                  SizedBox(width: 10),
                  Expanded(child: _SkeletonBox(height: 68, radius: 16)),
                ],
              ),
              const SizedBox(height: 12),
              for (var i = 0; i < 3; i++) ...[
                const _SkeletonBox(height: 62, radius: 16),
                const SizedBox(height: 10),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _SkeletonBox extends StatelessWidget {
  const _SkeletonBox({required this.height, required this.radius});

  final double height;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Container(
      height: height,
      decoration: BoxDecoration(
        color: scheme.outlineVariant.withValues(alpha: 0.28),
        borderRadius: BorderRadius.circular(radius),
      ),
    );
  }
}
