import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/constants/app_constants.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/nutrition_calc.dart';
import '../../models/app_settings.dart';
import '../../models/diabetes_models.dart';
import '../../models/meal_models.dart';
import '../../models/server_config.dart';
import '../../providers.dart';
import '../../services/meal_repository.dart';
import '../../services/sync_service.dart';
import '../../services/vision_nutrition_service.dart';
import '../diabetes/glucose_screen.dart';
import '../diabetes/weekly_report_screen.dart';
import '../membership/membership_screen.dart';
import '../widgets/entry_widgets.dart';

/// 设置页：个人目标与 TDEE、识别引擎与密钥、本地数据导出、隐私说明。
class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  // ---- 目标表单 ----
  Gender _gender = Gender.unspecified;
  ActivityLevel _activity = ActivityLevel.light;
  FitnessGoal _goal = FitnessGoal.maintain;
  bool _manualTarget = false;
  final TextEditingController _ageCtrl = TextEditingController();
  final TextEditingController _heightCtrl = TextEditingController();
  final TextEditingController _weightCtrl = TextEditingController();
  final TextEditingController _targetCalCtrl = TextEditingController();
  final TextEditingController _targetProteinCtrl = TextEditingController();
  final TextEditingController _targetCarbCtrl = TextEditingController();
  final TextEditingController _targetFatCtrl = TextEditingController();

  // ---- 识别引擎表单 ----
  RecognitionEngine _engine = RecognitionEngine.server;
  final TextEditingController _geminiKeyCtrl = TextEditingController();
  final TextEditingController _openaiKeyCtrl = TextEditingController();
  final TextEditingController _supabaseUrlCtrl = TextEditingController();
  final TextEditingController _supabaseAnonCtrl = TextEditingController();
  final TextEditingController _geminiModelCtrl = TextEditingController();
  final TextEditingController _openaiModelCtrl = TextEditingController();
  bool _obscureGemini = true;
  bool _obscureOpenai = true;
  bool _obscureSupabase = true;

  bool _savingGoal = false;
  bool _savingEngine = false;

  // ---- 糖尿病 / 碳水预算 ----
  final TextEditingController _carbBudgetCtrl = TextEditingController();
  bool _carbBudgetManual = false;

  @override
  void initState() {
    super.initState();
    _loadFromSettings(ref.read(settingsProvider));
  }

  @override
  void dispose() {
    _ageCtrl.dispose();
    _heightCtrl.dispose();
    _weightCtrl.dispose();
    _targetCalCtrl.dispose();
    _targetProteinCtrl.dispose();
    _targetCarbCtrl.dispose();
    _targetFatCtrl.dispose();
    _geminiKeyCtrl.dispose();
    _openaiKeyCtrl.dispose();
    _supabaseUrlCtrl.dispose();
    _supabaseAnonCtrl.dispose();
    _geminiModelCtrl.dispose();
    _openaiModelCtrl.dispose();
    _carbBudgetCtrl.dispose();
    super.dispose();
  }

  void _loadFromSettings(AppSettings settings) {
    final UserProfile profile = settings.profile;
    _gender = profile.gender;
    _activity = profile.activityLevel;
    _goal = profile.goal;
    _ageCtrl.text = profile.age.toString();
    _heightCtrl.text = _formatNumber(profile.heightCm);
    _weightCtrl.text = _formatNumber(profile.weightKg);
    _manualTarget = settings.targetIsManual;
    _setTargetControllers(settings.dailyTarget);

    _engine = settings.engine;
    _geminiKeyCtrl.text = settings.geminiApiKey;
    _openaiKeyCtrl.text = settings.openaiApiKey;
    _supabaseUrlCtrl.text = settings.supabaseUrl;
    _supabaseAnonCtrl.text = settings.supabaseAnonKey;
    _geminiModelCtrl.text = settings.geminiModel;
    _openaiModelCtrl.text = settings.openAiModel;
    _carbBudgetManual = settings.carbBudgetGrams != null;
    _carbBudgetCtrl.text = settings.carbBudgetGrams == null
        ? ''
        : _formatNumber(settings.carbBudgetGrams!);
  }

  void _setTargetControllers(DailyTarget target) {
    _targetCalCtrl.text = _formatNumber(target.calories);
    _targetProteinCtrl.text = _formatNumber(target.protein);
    _targetCarbCtrl.text = _formatNumber(target.carbs);
    _targetFatCtrl.text = _formatNumber(target.fat);
  }

  String _formatNumber(double value) {
    if (value == value.roundToDouble()) return value.toInt().toString();
    return value.toStringAsFixed(1);
  }

  double _parseDouble(TextEditingController controller, double fallback) {
    final double? value = double.tryParse(controller.text.trim());
    if (value == null || value.isNaN || value.isInfinite) return fallback;
    return value;
  }

  int _parseInt(TextEditingController controller, int fallback) {
    final double? value = double.tryParse(controller.text.trim());
    if (value == null || value.isNaN || value.isInfinite) return fallback;
    return value.round();
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  UserProfile _draftProfile() {
    final int age = _parseInt(_ageCtrl, 30).clamp(10, 120);
    final double height = _parseDouble(_heightCtrl, 170).clamp(100, 250);
    final double weight = _parseDouble(_weightCtrl, 65).clamp(25, 300);
    final UserProfile current = ref.read(settingsProvider).profile;
    return UserProfile(
      gender: _gender,
      age: age,
      heightCm: height,
      weightKg: weight,
      activityLevel: _activity,
      goal: _goal,
      diabetesEnabled: current.diabetesEnabled,
      diabetesType: current.diabetesType,
    );
  }

  void _onProfileChanged() {
    if (!_manualTarget) {
      _setTargetControllers(
        NutritionCalc.recommendedTarget(_draftProfile()),
      );
    }
    setState(() {});
  }

  Future<void> _saveGoal() async {
    if (_savingGoal) return;
    final int age = _parseInt(_ageCtrl, -1);
    final double height = _parseDouble(_heightCtrl, -1);
    final double weight = _parseDouble(_weightCtrl, -1);
    if (age < 10 || age > 120) {
      _showMessage('请填写 10–120 之间的年龄');
      return;
    }
    if (height < 100 || height > 250) {
      _showMessage('请填写 100–250 cm 之间的身高');
      return;
    }
    if (weight < 25 || weight > 300) {
      _showMessage('请填写 25–300 kg 之间的体重');
      return;
    }

    final UserProfile currentProfile = ref.read(settingsProvider).profile;
    final UserProfile profile = UserProfile(
      gender: _gender,
      age: age,
      heightCm: height,
      weightKg: weight,
      activityLevel: _activity,
      goal: _goal,
      diabetesEnabled: currentProfile.diabetesEnabled,
      diabetesType: currentProfile.diabetesType,
    );

    DailyTarget? manualTarget;
    if (_manualTarget) {
      manualTarget = DailyTarget(
        calories: _parseDouble(_targetCalCtrl, 0),
        protein: _parseDouble(_targetProteinCtrl, 0),
        carbs: _parseDouble(_targetCarbCtrl, 0),
        fat: _parseDouble(_targetFatCtrl, 0),
      );
      if (!manualTarget.isValid) {
        _showMessage('请填写有效的每日热量与三大营养素目标');
        return;
      }
    }

    setState(() => _savingGoal = true);
    try {
      await ref.read(settingsProvider.notifier).saveGoalSettings(
            profile: profile,
            manual: _manualTarget,
            manualTarget: manualTarget,
          );
      if (!mounted) return;
      final DailyTarget saved = ref.read(settingsProvider).dailyTarget;
      setState(() {
        _savingGoal = false;
        _setTargetControllers(saved);
      });
      _showMessage('已保存目标设置');
    } catch (error) {
      if (!mounted) return;
      setState(() => _savingGoal = false);
      _showMessage('保存失败：$error');
    }
  }

  Future<void> _saveEngine() async {
    if (_savingEngine) return;
    final String geminiKey = _geminiKeyCtrl.text.trim();
    final String openaiKey = _openaiKeyCtrl.text.trim();
    final String supabaseUrl = _supabaseUrlCtrl.text.trim();
    final String supabaseAnon = _supabaseAnonCtrl.text.trim();
    final String geminiModel = _geminiModelCtrl.text.trim();
    final String openaiModel = _openaiModelCtrl.text.trim();

    switch (_engine) {
      case RecognitionEngine.server:
      case RecognitionEngine.demo:
        break;
      case RecognitionEngine.gemini:
        if (geminiKey.isEmpty) {
          _showMessage('请填写 Gemini API Key');
          return;
        }
      case RecognitionEngine.openai:
        if (openaiKey.isEmpty) {
          _showMessage('请填写 OpenAI API Key');
          return;
        }
      case RecognitionEngine.supabaseProxy:
        if (!supabaseUrl.startsWith('https://') || supabaseAnon.isEmpty) {
          _showMessage('请填写 https:// 开头的 Supabase URL 与 anon key');
          return;
        }
    }

    setState(() => _savingEngine = true);
    try {
      await ref.read(settingsProvider.notifier).saveEngineSettings(
            engine: _engine,
            geminiApiKey: geminiKey,
            openaiApiKey: openaiKey,
            supabaseUrl: supabaseUrl,
            supabaseAnonKey: supabaseAnon,
            geminiModel: geminiModel.isEmpty
                ? AppConstants.defaultGeminiModel
                : geminiModel,
            openAiModel: openaiModel.isEmpty
                ? AppConstants.defaultOpenAiModel
                : openaiModel,
          );
      if (!mounted) return;
      setState(() {
        _savingEngine = false;
        _geminiModelCtrl.text = ref.read(settingsProvider).geminiModel;
        _openaiModelCtrl.text = ref.read(settingsProvider).openAiModel;
      });
      _showMessage('已保存识别设置（${_engine.label}）');
    } catch (error) {
      if (!mounted) return;
      setState(() => _savingEngine = false);
      _showMessage('保存失败：$error');
    }
  }

  Future<void> _exportData() async {
    final List<MealEntry> entries =
        ref.read(entriesProvider).asData?.value ?? const <MealEntry>[];
    final AppSettings settings = ref.read(settingsProvider);
    final String json = buildExportJson(
      entries: entries,
      settings: settings,
      glucose: ref.read(glucoseProvider),
    );

    await showDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          title: Text('本地数据导出（${entries.length} 条记录）'),
          content: SizedBox(
            width: double.maxFinite,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 360),
              child: SingleChildScrollView(
                child: SelectableText(
                  json,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 11.5,
                    height: 1.4,
                  ),
                ),
              ),
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('关闭'),
            ),
            FilledButton.icon(
              style: FilledButton.styleFrom(minimumSize: const Size(120, 44)),
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: json));
                if (dialogContext.mounted) {
                  Navigator.of(dialogContext).pop();
                }
                _showMessage('已复制导出 JSON 到剪贴板');
              },
              icon: const Icon(Icons.copy_rounded, size: 18),
              label: const Text('复制 JSON'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _openFeedback() async {
    final TextEditingController controller = TextEditingController();
    final bool? submitted = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) {
        bool sending = false;
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setDialogState) {
            return AlertDialog(
              title: const Text('意见反馈'),
              content: TextField(
                controller: controller,
                maxLines: 5,
                maxLength: 1000,
                decoration: const InputDecoration(
                  hintText: '说说你的建议或遇到的问题…',
                  border: OutlineInputBorder(),
                ),
              ),
              actions: <Widget>[
                TextButton(
                  onPressed: sending
                      ? null
                      : () => Navigator.of(dialogContext).pop(false),
                  child: const Text('取消'),
                ),
                FilledButton(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(88, 44),
                  ),
                  onPressed: sending
                      ? null
                      : () async {
                          final String content = controller.text.trim();
                          if (content.isEmpty) return;
                          setDialogState(() => sending = true);
                          try {
                            await ref
                                .read(serverClientProvider)
                                .submitFeedback(content);
                            if (dialogContext.mounted) {
                              Navigator.of(dialogContext).pop(true);
                            }
                          } on VisionServiceException catch (error) {
                            setDialogState(() => sending = false);
                            _showMessage('反馈发送失败：${error.message}');
                          } catch (error) {
                            setDialogState(() => sending = false);
                            _showMessage('反馈发送失败，请检查网络后重试。');
                          }
                        },
                  child: Text(sending ? '发送中…' : '发送'),
                ),
              ],
            );
          },
        );
      },
    );
    controller.dispose();
    if (submitted == true) {
      _showMessage('反馈已发送，谢谢！');
    }
  }

  Future<void> _clearSecretsAndReset() async {
    final bool confirmed = await showConfirmDialog(
      context,
      title: '清除密钥与重置设置？',
      message: '将删除本机保存的全部 API Key 与服务器令牌，识别引擎与设置恢复默认；'
          '用餐记录与个人目标保留。此操作无法恢复。',
      confirmLabel: '清除并重置',
    );
    if (!confirmed || !mounted) return;
    try {
      await ref.read(settingsProvider.notifier).clearSecretsAndReset();
      if (!mounted) return;
      setState(() => _loadFromSettings(ref.read(settingsProvider)));
      _showMessage('已清除密钥并重置设置');
    } catch (error) {
      _showMessage('操作失败：$error');
    }
  }

  Future<void> _clearRecords() async {
    final bool confirmed = await showConfirmDialog(
      context,
      title: '清空全部记录？',
      message: '将删除所有用餐记录与本地餐食图片，删除会同步到服务器；设置和个人目标保留。此操作无法恢复。',
      confirmLabel: '清空',
    );
    if (!confirmed || !mounted) return;
    await ref.read(entriesProvider.notifier).clearAll();
    try {
      final Directory documents = await getApplicationDocumentsDirectory();
      final Directory imageDir = Directory('${documents.path}/meal_images');
      if (await imageDir.exists()) {
        await imageDir.delete(recursive: true);
      }
    } catch (_) {
      // 图片目录清理失败不影响记录清空。
    }
    _showMessage('已清空本地记录');
  }

  /// 公告区块（服务器 config 下发；设置页常驻展示，不受当日关闭影响）。
  List<Widget> _buildAnnouncementSection(ThemeData theme, ColorScheme scheme) {
    final ServerConfig config = ref.watch(serverConfigProvider);
    if (!config.hasAnnouncement &&
        !config.needsUpgrade(AppConstants.appVersion)) {
      return const <Widget>[];
    }
    return <Widget>[
      const _SectionTitle(icon: Icons.campaign_outlined, title: '公告'),
      SectionCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (config.hasAnnouncement)
              Text(
                config.announcement,
                style: const TextStyle(fontSize: 14, height: 1.55),
              ),
            if (config.needsUpgrade(AppConstants.appVersion)) ...<Widget>[
              if (config.hasAnnouncement) const SizedBox(height: 8),
              Text(
                '当前版本 v${AppConstants.appVersion} 低于最低支持版本 '
                'v${config.minVersion}，请更新 App。',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: scheme.error,
                ),
              ),
            ],
          ],
        ),
      ),
      const SizedBox(height: 22),
    ];
  }

  /// 会员中心入口 + 同步状态 + 服务器配额/默认模型展示。
  Widget _buildMembershipSyncCard(ThemeData theme, ColorScheme scheme) {
    final MembershipState membership = ref.watch(membershipProvider);
    final SyncState sync = ref.watch(syncProvider);
    final ServerConfig config = ref.watch(serverConfigProvider);
    final bool isMember = membership.isMember;
    final int quota = membership.me?.dailyQuota ??
        config.dailyQuota ??
        AppConstants.freeDailyQuota;
    final String syncText = switch (sync.status) {
      SyncStatus.syncing => '同步中…',
      SyncStatus.synced => sync.lastSyncedAt == null
          ? '已同步'
          : '已同步 · 上次 ${sync.lastSyncedAt!.month}月${sync.lastSyncedAt!.day}日 '
              '${sync.lastSyncedAt!.hour.toString().padLeft(2, '0')}:'
              '${sync.lastSyncedAt!.minute.toString().padLeft(2, '0')}',
      SyncStatus.offlinePending => '离线待同步（本地数据已保留，将自动重试）',
      SyncStatus.memberOnly => '云同步为会员功能，当前记录仅保存在本机',
      SyncStatus.idle => '尚未同步',
    };
    return SectionCard(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        children: <Widget>[
          ListTile(
            leading: Icon(
              Icons.workspace_premium_outlined,
              color: scheme.primary,
            ),
            title: const Text('会员中心'),
            subtitle: Text(
              isMember
                  ? '会员生效中 · 每日识别配额 $quota 次（公平使用上限）'
                  : membership.billingEnabled == true
                      ? '免费版每日 $quota 次识别 · 会员 '
                          '${AppConstants.memberMonthlyPriceText} / '
                          '${AppConstants.memberYearlyPriceText}'
                      : '收费即将开通 · 当前每日 $quota 次识别',
            ),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () {
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (BuildContext context) => const MembershipScreen(),
                ),
              );
            },
          ),
          const Divider(height: 1, indent: 16, endIndent: 16),
          ListTile(
            leading: Icon(
              sync.status == SyncStatus.synced
                  ? Icons.cloud_done_outlined
                  : sync.status == SyncStatus.syncing
                      ? Icons.sync_rounded
                      : Icons.cloud_off_outlined,
              color: scheme.primary,
            ),
            title: const Text('云同步'),
            subtitle: Text(
              '$syncText\n餐食、档案、设置与血糖以服务器为准，本地缓存离线可看。'
              '${config.defaultModel.isEmpty ? '' : '\n服务器默认模型：${config.defaultModel}'}',
            ),
            isThreeLine: true,
            trailing: sync.status == SyncStatus.memberOnly
                ? TextButton(
                    onPressed: () => showMembershipUpsell(
                      context,
                      featureName: '云同步',
                    ),
                    child: const Text('了解会员'),
                  )
                : TextButton(
                    onPressed: sync.status == SyncStatus.syncing
                        ? null
                        : () => ref.read(syncProvider.notifier).syncNow(),
                    child: const Text('立即同步'),
                  ),
          ),
        ],
      ),
    );
  }

  /// 糖尿病管理区块：模式开关、类型、碳水预算、血糖/周报入口。
  /// features.diabetes 关闭时整块隐藏；免费用户操作走会员引导。
  List<Widget> _buildDiabetesSection(ThemeData theme, ColorScheme scheme) {
    if (!ref.watch(diabetesFeatureProvider)) return const <Widget>[];
    final AppSettings settings = ref.watch(settingsProvider);
    final UserProfile profile = settings.profile;
    final bool canUsePremium = ref.watch(membershipProvider).canUsePremium;
    final double autoBudget =
        CarbBudget.autoBudgetGrams(settings.dailyTarget.calories);
    final double effectiveBudget = ref.watch(carbBudgetProvider);

    Future<void> guardPremium(Future<void> Function() action) async {
      if (!canUsePremium) {
        await showMembershipUpsell(context, featureName: '糖尿病管理');
        return;
      }
      await action();
    }

    return <Widget>[
      const SizedBox(height: 22),
      const _SectionTitle(
        icon: Icons.monitor_heart_outlined,
        title: '糖尿病管理',
      ),
      SectionCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SwitchListTile(
              value: profile.diabetesEnabled && canUsePremium,
              contentPadding: EdgeInsets.zero,
              title: const Text(
                '糖尿病模式',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
              ),
              subtitle: Text(
                canUsePremium
                    ? '每餐显示碳水克数，高 GI 食物红色提示，跟踪每日碳水预算'
                    : '会员功能：碳水预算、高 GI 提示、血糖与周报',
                style: TextStyle(
                  fontSize: 12.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              onChanged: (bool value) {
                guardPremium(() async {
                  await ref
                      .read(settingsProvider.notifier)
                      .saveDiabetesSettings(
                        enabled: value,
                        type: profile.diabetesType,
                      );
                  _showMessage(value ? '已开启糖尿病模式' : '已关闭糖尿病模式');
                });
              },
            ),
            const SizedBox(height: 8),
            Text(
              '糖尿病类型',
              style: theme.textTheme.bodyLarge?.copyWith(
                fontWeight: FontWeight.w600,
                fontSize: 14.5,
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<DiabetesType>(
                showSelectedIcon: false,
                segments: DiabetesType.values
                    .map(
                      (DiabetesType type) => ButtonSegment<DiabetesType>(
                        value: type,
                        label: Text(type.label),
                      ),
                    )
                    .toList(),
                selected: <DiabetesType>{profile.diabetesType},
                onSelectionChanged: (Set<DiabetesType> selection) {
                  guardPremium(() async {
                    await ref
                        .read(settingsProvider.notifier)
                        .saveDiabetesSettings(
                          enabled: profile.diabetesEnabled,
                          type: selection.first,
                        );
                  });
                },
              ),
            ),
            const SizedBox(height: 16),
            SwitchListTile(
              value: _carbBudgetManual,
              contentPadding: EdgeInsets.zero,
              title: const Text(
                '手动设置每日碳水预算',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
              ),
              subtitle: Text(
                _carbBudgetManual
                    ? '当前生效 ${NutritionCalc.formatNumber(effectiveBudget)} g/日'
                    : '自动：总热量目标 45% 折算，当前 '
                        '${NutritionCalc.formatNumber(autoBudget)} g/日',
                style: TextStyle(
                  fontSize: 12.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              onChanged: (bool value) {
                guardPremium(() async {
                  setState(() {
                    _carbBudgetManual = value;
                    if (value && _carbBudgetCtrl.text.isEmpty) {
                      _carbBudgetCtrl.text = _formatNumber(autoBudget);
                    }
                  });
                  if (!value) {
                    await ref
                        .read(settingsProvider.notifier)
                        .saveCarbBudget(null);
                    _showMessage('碳水预算已恢复自动折算');
                  }
                });
              },
            ),
            if (_carbBudgetManual) ...<Widget>[
              const SizedBox(height: 6),
              Row(
                children: <Widget>[
                  Expanded(
                    child: _numberField(
                      controller: _carbBudgetCtrl,
                      label: '每日碳水预算',
                      suffix: 'g',
                    ),
                  ),
                  const SizedBox(width: 12),
                  FilledButton(
                    onPressed: () {
                      guardPremium(() async {
                        final double grams = _parseDouble(_carbBudgetCtrl, 0);
                        if (grams <= 0 || grams > 2000) {
                          _showMessage('请填写 1–2000 之间的碳水预算（克）');
                          return;
                        }
                        await ref
                            .read(settingsProvider.notifier)
                            .saveCarbBudget(grams);
                        _showMessage(
                          '已保存碳水预算 ${NutritionCalc.formatNumber(grams)} g/日',
                        );
                      });
                    },
                    child: const Text('保存预算'),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 14),
            Row(
              children: <Widget>[
                if (ref.watch(glucoseFeatureProvider)) ...<Widget>[
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () {
                        guardPremium(() async {
                          await Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (BuildContext context) =>
                                  const GlucoseScreen(),
                            ),
                          );
                        });
                      },
                      icon: const Icon(Icons.water_drop_outlined, size: 18),
                      label: const Text('血糖记录'),
                    ),
                  ),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () {
                      guardPremium(() async {
                        await Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (BuildContext context) =>
                                const WeeklyReportScreen(),
                          ),
                        );
                      });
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
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final UserProfile draft = _draftProfile();
    final double bmr = NutritionCalc.bmrForProfile(draft);
    final double tdee = NutritionCalc.tdeeForProfile(draft);
    final DailyTarget recommended = NutritionCalc.recommendedTarget(draft);

    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 130),
        children: <Widget>[
          ..._buildAnnouncementSection(theme, scheme),
          const _SectionTitle(
            icon: Icons.workspace_premium_outlined,
            title: '会员与同步',
          ),
          _buildMembershipSyncCard(theme, scheme),
          const SizedBox(height: 22),
          const _SectionTitle(
            icon: Icons.tune_rounded,
            title: '个人目标与 TDEE',
          ),
          SectionCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '性别',
                  style: theme.textTheme.bodyLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                    fontSize: 14.5,
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<Gender>(
                    showSelectedIcon: false,
                    segments: Gender.values
                        .map(
                          (Gender gender) => ButtonSegment<Gender>(
                            value: gender,
                            label: Text(gender.label),
                          ),
                        )
                        .toList(),
                    selected: <Gender>{_gender},
                    onSelectionChanged: (Set<Gender> selection) {
                      _gender = selection.first;
                      _onProfileChanged();
                    },
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: _numberField(
                        controller: _ageCtrl,
                        label: '年龄',
                        suffix: '岁',
                        allowDecimal: false,
                        onChanged: (_) => _onProfileChanged(),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _numberField(
                        controller: _heightCtrl,
                        label: '身高',
                        suffix: 'cm',
                        onChanged: (_) => _onProfileChanged(),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _numberField(
                        controller: _weightCtrl,
                        label: '体重',
                        suffix: 'kg',
                        onChanged: (_) => _onProfileChanged(),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                DropdownButtonFormField<ActivityLevel>(
                  initialValue: _activity,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: '日常活动水平',
                  ),
                  items: ActivityLevel.values
                      .map(
                        (ActivityLevel level) =>
                            DropdownMenuItem<ActivityLevel>(
                          value: level,
                          child: Text(level.label),
                        ),
                      )
                      .toList(),
                  onChanged: (ActivityLevel? value) {
                    if (value == null) return;
                    _activity = value;
                    _onProfileChanged();
                  },
                ),
                const SizedBox(height: 6),
                Text(
                  '${_activity.label}：${_activity.description}'
                  '（TDEE 系数 ×${_activity.factor}）',
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  '健身目标',
                  style: theme.textTheme.bodyLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                    fontSize: 14.5,
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<FitnessGoal>(
                    showSelectedIcon: false,
                    segments: FitnessGoal.values
                        .map(
                          (FitnessGoal goal) => ButtonSegment<FitnessGoal>(
                            value: goal,
                            label: Text(goal.label),
                          ),
                        )
                        .toList(),
                    selected: <FitnessGoal>{_goal},
                    onSelectionChanged: (Set<FitnessGoal> selection) {
                      _goal = selection.first;
                      _onProfileChanged();
                    },
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  _goal.description,
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 16),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(13),
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      _FormulaRow(
                        label: '基础代谢 BMR',
                        value: '${NutritionCalc.formatNumber(bmr)} 千卡/天',
                      ),
                      const SizedBox(height: 6),
                      _FormulaRow(
                        label: '每日总消耗 TDEE',
                        value: '${NutritionCalc.formatNumber(tdee)} 千卡/天',
                      ),
                      const SizedBox(height: 6),
                      _FormulaRow(
                        label: '推荐每日目标',
                        value:
                            '${NutritionCalc.formatNumber(recommended.calories)} 千卡',
                        highlight: true,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '推荐配比：蛋白质 ${NutritionCalc.formatNumber(recommended.protein)} g'
                        ' · 碳水 ${NutritionCalc.formatNumber(recommended.carbs)} g'
                        ' · 脂肪 ${NutritionCalc.formatNumber(recommended.fat)} g',
                        style: TextStyle(
                          fontSize: 12,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  value: _manualTarget,
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    '手动覆写每日目标',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: Text(
                    _manualTarget ? '下方 4 项可自由填写' : '关闭时按 BMR / TDEE 自动计算',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  onChanged: (bool value) {
                    setState(() {
                      _manualTarget = value;
                      if (value) {
                        _setTargetControllers(recommended);
                      } else {
                        _setTargetControllers(recommended);
                      }
                    });
                  },
                ),
                const SizedBox(height: 6),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: _numberField(
                        controller: _targetCalCtrl,
                        label: '热量',
                        suffix: '千卡',
                        enabled: _manualTarget,
                        allowDecimal: true,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _numberField(
                        controller: _targetProteinCtrl,
                        label: '蛋白质',
                        suffix: 'g',
                        enabled: _manualTarget,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: _numberField(
                        controller: _targetCarbCtrl,
                        label: '碳水',
                        suffix: 'g',
                        enabled: _manualTarget,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _numberField(
                        controller: _targetFatCtrl,
                        label: '脂肪',
                        suffix: 'g',
                        enabled: _manualTarget,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: _savingGoal ? null : _saveGoal,
                  icon: _savingGoal
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.check_rounded),
                  label: Text(_savingGoal ? '保存中…' : '保存目标设置'),
                ),
              ],
            ),
          ),
          ..._buildDiabetesSection(theme, scheme),
          const SizedBox(height: 22),
          const _SectionTitle(
            icon: Icons.auto_awesome_rounded,
            title: '识别引擎',
          ),
          SectionCard(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 16),
            child: RadioGroup<RecognitionEngine>(
              groupValue: _engine,
              onChanged: (RecognitionEngine? value) {
                if (value == null) return;
                setState(() => _engine = value);
              },
              child: Column(
                children: <Widget>[
                  for (final RecognitionEngine engine
                      in RecognitionEngine.values)
                    RadioListTile<RecognitionEngine>(
                      value: engine,
                      title: Text(
                        engine.label,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      subtitle: Text(
                        engine.description,
                        style: TextStyle(
                          fontSize: 12.5,
                          height: 1.4,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                      dense: true,
                    ),
                  const Divider(height: 20),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: _buildEngineConfig(theme, scheme),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 22),
          const _SectionTitle(
            icon: Icons.storage_rounded,
            title: '本地数据',
          ),
          SectionCard(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              children: <Widget>[
                ListTile(
                  leading: Icon(
                    Icons.download_rounded,
                    color: scheme.primary,
                  ),
                  title: const Text('导出本地数据 (JSON)'),
                  subtitle: const Text('包含记录、目标与设置，不包含任何 API Key'),
                  onTap: _exportData,
                ),
                const Divider(height: 1, indent: 16, endIndent: 16),
                ListTile(
                  leading: Icon(
                    Icons.feedback_outlined,
                    color: scheme.primary,
                  ),
                  title: const Text('意见反馈'),
                  subtitle: const Text('通过拍卡记服务器发送给我们'),
                  onTap: _openFeedback,
                ),
                const Divider(height: 1, indent: 16, endIndent: 16),
                ListTile(
                  leading: const Icon(
                    Icons.key_off_outlined,
                    color: AppColors.overTarget,
                  ),
                  title: const Text(
                    '清除密钥与重置设置',
                    style: TextStyle(color: AppColors.overTarget),
                  ),
                  subtitle: const Text('删除全部 API Key 与服务器令牌，设置恢复默认'),
                  onTap: _clearSecretsAndReset,
                ),
                const Divider(height: 1, indent: 16, endIndent: 16),
                ListTile(
                  leading: const Icon(
                    Icons.delete_sweep_outlined,
                    color: AppColors.overTarget,
                  ),
                  title: const Text(
                    '清空本地记录',
                    style: TextStyle(color: AppColors.overTarget),
                  ),
                  subtitle: const Text('删除全部用餐记录与本地图片（设置与目标保留）'),
                  onTap: _clearRecords,
                ),
              ],
            ),
          ),
          const SizedBox(height: 22),
          const _SectionTitle(
            icon: Icons.privacy_tip_outlined,
            title: '隐私说明',
          ),
          SectionCard(
            child: Text(
              AppConstants.privacySummary,
              style: TextStyle(
                fontSize: 13,
                height: 1.6,
                color: scheme.onSurface,
              ),
            ),
          ),
          const SizedBox(height: 16),
          SectionCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Icon(
                      Icons.info_outline_rounded,
                      size: 18,
                      color: scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '免责声明',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  AppConstants.disclaimer,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.6,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          Center(
            child: Text(
              '${AppConstants.appFullName} · v${AppConstants.appVersion} (${AppConstants.appBuildNumber})',
              style: TextStyle(
                fontSize: 12,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEngineConfig(ThemeData theme, ColorScheme scheme) {
    switch (_engine) {
      case RecognitionEngine.server:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '默认引擎，无需任何配置：照片发送到 snapcal.workbao.net 识别，'
              '服务器不保存照片与菜品。每日有免费次数，用完后可明天再用或切换其它引擎。',
              style: TextStyle(
                fontSize: 13,
                height: 1.55,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            _saveEngineButton(),
          ],
        );
      case RecognitionEngine.demo:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '演示模式无需配置：会使用内置的示例菜品走通整个识别与记录流程，并在结果页标注「演示数据」，演示记录不计入每日总量。',
              style: TextStyle(
                fontSize: 13,
                height: 1.55,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            _saveEngineButton(),
          ],
        );
      case RecognitionEngine.gemini:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            _secretField(
              controller: _geminiKeyCtrl,
              label: 'Gemini API Key',
              obscure: _obscureGemini,
              onToggle: () => setState(() => _obscureGemini = !_obscureGemini),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _geminiModelCtrl,
              decoration: const InputDecoration(
                labelText: '模型名称',
                helperText: '默认 ${AppConstants.defaultGeminiModel}',
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '直连模式会用你的 Key 从手机直接请求 Gemini，Key 只保存在本机；适合个人测试，正式上架建议改用 Supabase 代理。',
              style: TextStyle(
                fontSize: 12,
                height: 1.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            _saveEngineButton(),
          ],
        );
      case RecognitionEngine.openai:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            _secretField(
              controller: _openaiKeyCtrl,
              label: 'OpenAI API Key',
              obscure: _obscureOpenai,
              onToggle: () => setState(() => _obscureOpenai = !_obscureOpenai),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _openaiModelCtrl,
              decoration: const InputDecoration(
                labelText: '模型名称',
                helperText: '默认 ${AppConstants.defaultOpenAiModel}',
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '直连模式会用你的 Key 从手机直接请求 OpenAI，Key 只保存在本机；适合个人测试，正式上架建议改用 Supabase 代理。',
              style: TextStyle(
                fontSize: 12,
                height: 1.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            _saveEngineButton(),
          ],
        );
      case RecognitionEngine.supabaseProxy:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            TextField(
              controller: _supabaseUrlCtrl,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Supabase Project URL',
                hintText: 'https://<project-ref>.supabase.co',
              ),
            ),
            const SizedBox(height: 12),
            _secretField(
              controller: _supabaseAnonCtrl,
              label: 'Supabase anon key',
              obscure: _obscureSupabase,
              onToggle: () =>
                  setState(() => _obscureSupabase = !_obscureSupabase),
            ),
            const SizedBox(height: 8),
            Text(
              '生产推荐：模型 API Key 只保存在 Supabase Edge Function 的密钥里，'
              '客户端只携带 anon key。部署方式见项目 README 的「接入 Supabase」章节。',
              style: TextStyle(
                fontSize: 12,
                height: 1.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            _saveEngineButton(),
          ],
        );
    }
  }

  Widget _saveEngineButton() {
    return SizedBox(
      width: double.infinity,
      child: FilledButton.icon(
        onPressed: _savingEngine ? null : _saveEngine,
        icon: _savingEngine
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.save_rounded),
        label: Text(_savingEngine ? '保存中…' : '保存识别设置'),
      ),
    );
  }

  Widget _secretField({
    required TextEditingController controller,
    required String label,
    required bool obscure,
    required VoidCallback onToggle,
  }) {
    return TextField(
      controller: controller,
      obscureText: obscure,
      autocorrect: false,
      enableSuggestions: false,
      decoration: InputDecoration(
        labelText: label,
        suffixIcon: IconButton(
          onPressed: onToggle,
          tooltip: obscure ? '显示' : '隐藏',
          icon: Icon(
            obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined,
          ),
        ),
      ),
    );
  }

  Widget _numberField({
    required TextEditingController controller,
    required String label,
    required String suffix,
    bool allowDecimal = true,
    bool enabled = true,
    ValueChanged<String>? onChanged,
  }) {
    return TextField(
      controller: controller,
      enabled: enabled,
      onChanged: onChanged,
      keyboardType: TextInputType.numberWithOptions(decimal: allowDecimal),
      inputFormatters: <TextInputFormatter>[
        FilteringTextInputFormatter.allow(
          allowDecimal ? RegExp(r'[0-9.]') : RegExp(r'[0-9]'),
        ),
      ],
      decoration: InputDecoration(
        labelText: label,
        suffixText: suffix,
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle({required this.icon, required this.title});

  final IconData icon;
  final String title;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8),
      child: Row(
        children: <Widget>[
          Icon(icon, size: 19, color: scheme.primary),
          const SizedBox(width: 6),
          Text(
            title,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w800,
              fontSize: 16,
            ),
          ),
        ],
      ),
    );
  }
}

class _FormulaRow extends StatelessWidget {
  const _FormulaRow({
    required this.label,
    required this.value,
    this.highlight = false,
  });

  final String label;
  final String value;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Row(
      children: <Widget>[
        Text(
          label,
          style: TextStyle(
            fontSize: 13,
            color: scheme.onSurfaceVariant,
          ),
        ),
        const Spacer(),
        Text(
          value,
          style: TextStyle(
            fontSize: highlight ? 15 : 13.5,
            fontWeight: highlight ? FontWeight.w800 : FontWeight.w600,
            color: highlight ? scheme.primary : scheme.onSurface,
          ),
        ),
      ],
    );
  }
}
