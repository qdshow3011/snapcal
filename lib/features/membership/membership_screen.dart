import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/constants/app_constants.dart';
import '../../core/utils/date_utils.dart';
import '../../models/billing_models.dart';
import '../../providers.dart';
import '../../services/vision_nutrition_service.dart';
import '../widgets/entry_widgets.dart';

/// 会员引导弹窗：免费用户点高级入口（糖尿病/周报/云同步）时弹出。
Future<void> showMembershipUpsell(
  BuildContext context, {
  required String featureName,
}) async {
  await showDialog<void>(
    context: context,
    builder: (BuildContext dialogContext) {
      return Consumer(
        builder: (BuildContext context, WidgetRef ref, Widget? child) {
          final MembershipState membership = ref.watch(membershipProvider);
          final bool billingEnabled = membership.billingEnabled == true;
          return AlertDialog(
            title: Text('$featureName是会员功能'),
            content: Text(
              '开通会员（${AppConstants.memberMonthlyPriceText} / '
              '${AppConstants.memberYearlyPriceText}）可解锁：识别配额大幅提高、'
              '糖尿病管理、周报、云同步全功能。\n'
              '免费版每日 ${AppConstants.freeDailyQuota} 次识别与基础记录不受影响。'
              '${billingEnabled ? '' : '\n收费即将开通，敬请期待。'}',
              style: const TextStyle(height: 1.55),
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('知道了'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  minimumSize: const Size(104, 44),
                ),
                onPressed: () {
                  Navigator.of(dialogContext).pop();
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (BuildContext context) =>
                          const MembershipScreen(),
                    ),
                  );
                },
                child: Text(billingEnabled ? '去开通' : '查看会员中心'),
              ),
            ],
          );
        },
      );
    },
  );
}

/// 会员中心：当前权益、免费 vs 会员对比、商品与购买（KEpay 收银台）。
class MembershipScreen extends ConsumerStatefulWidget {
  const MembershipScreen({super.key});

  @override
  ConsumerState<MembershipScreen> createState() => _MembershipScreenState();
}

class _MembershipScreenState extends ConsumerState<MembershipScreen>
    with WidgetsBindingObserver {
  bool _loading = true;
  String? _buyingProductId;
  bool _awaitingPayment = false;
  Timer? _pollTimer;
  int _pollCount = 0;
  bool _wasMember = false;
  int _creditsBefore = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pollTimer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 从浏览器支付返回 App 后，轮询权益确认到账。
    if (state == AppLifecycleState.resumed && _awaitingPayment) {
      _startPolling();
    }
  }

  Future<void> _refresh() async {
    await ref.read(membershipProvider.notifier).refresh();
    if (mounted) setState(() => _loading = false);
  }

  void _startPolling() {
    _pollTimer?.cancel();
    _pollCount = 0;
    _pollTimer = Timer.periodic(const Duration(seconds: 3), (Timer timer) {
      unawaited(_pollOnce());
    });
    unawaited(_pollOnce());
  }

  Future<void> _pollOnce() async {
    _pollCount++;
    await ref.read(membershipProvider.notifier).refresh();
    if (!mounted) return;
    final MembershipState membership = ref.read(membershipProvider);
    final bool arrived = membership.isMember && !_wasMember ||
        (membership.me?.credits ?? 0) > _creditsBefore;
    if (arrived) {
      _pollTimer?.cancel();
      setState(() => _awaitingPayment = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('支付成功，权益已到账')),
      );
      // 会员开通后立即同步一次。
      unawaited(ref.read(syncProvider.notifier).syncNow());
      return;
    }
    if (_pollCount >= 10) {
      _pollTimer?.cancel();
      setState(() => _awaitingPayment = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('尚未确认到账，如已支付请稍后点「刷新权益」')),
      );
    }
  }

  Future<void> _buy(BillingProduct product) async {
    if (_buyingProductId != null) return;
    setState(() => _buyingProductId = product.id);
    final MembershipState before = ref.read(membershipProvider);
    _wasMember = before.isMember;
    _creditsBefore = before.me?.credits ?? 0;
    try {
      final ({String orderId, String payUrl}) order =
          await ref.read(billingServiceProvider).createOrder(product.id);
      final Uri? uri = Uri.tryParse(order.payUrl);
      if (uri == null || !uri.hasScheme) {
        throw VisionServiceException('支付链接无效，请稍后重试。');
      }
      final bool launched =
          await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!launched) {
        throw VisionServiceException('无法打开支付页面，请检查浏览器后重试。');
      }
      if (mounted) {
        setState(() => _awaitingPayment = true);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('已打开收银台，支付完成后返回本页确认到账')),
        );
      }
    } on VisionServiceException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.message)));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('下单失败，请检查网络后重试')),
        );
      }
    } finally {
      if (mounted) setState(() => _buyingProductId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final MembershipState membership = ref.watch(membershipProvider);
    final MeInfo? me = membership.me;
    final ProductsResponse? products = membership.products;
    final bool isMember = membership.isMember;
    final int configQuota = ref.watch(
          serverConfigProvider.select((config) => config.dailyQuota),
        ) ??
        AppConstants.freeDailyQuota;
    final int? quota = me?.dailyQuota ?? (isMember ? null : configQuota);

    return Scaffold(
      appBar: AppBar(title: const Text('会员中心')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
        children: <Widget>[
          SectionCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Icon(
                      isMember
                          ? Icons.workspace_premium_rounded
                          : Icons.person_outline_rounded,
                      color: scheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      isMember ? '会员生效中' : '免费版',
                      style: theme.textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    const Spacer(),
                    TextButton.icon(
                      onPressed: _loading
                          ? null
                          : () {
                              setState(() => _loading = true);
                              unawaited(_refresh());
                            },
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: const Text('刷新权益'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                if (_loading && me == null)
                  const Text('正在加载权益…')
                else ...<Widget>[
                  if (isMember && me?.membershipUntil != null)
                    Text(
                      '会员到期：${formatFullDate(me!.membershipUntil!)}',
                      style: const TextStyle(fontSize: 14),
                    ),
                  if ((me?.credits ?? 0) > 0)
                    Text(
                      '剩余次数：${me!.credits} 次',
                      style: const TextStyle(fontSize: 14),
                    ),
                  Text(
                    isMember
                        ? '每日识别配额：${quota == null ? '大幅提高（公平使用上限）' : '$quota 次/日（公平使用上限）'}'
                        : '每日识别配额：${quota ?? AppConstants.freeDailyQuota} 次/日',
                    style: const TextStyle(fontSize: 14),
                  ),
                ],
                if (_awaitingPayment) ...<Widget>[
                  const SizedBox(height: 10),
                  const Row(
                    children: <Widget>[
                      SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      SizedBox(width: 8),
                      Expanded(child: Text('等待支付确认…支付完成后返回本页将自动刷新')),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 14),
          SectionCard(
            title: '免费 vs 会员',
            child: Column(
              children: <Widget>[
                _compareRow(
                  context,
                  '每日识别次数',
                  '${AppConstants.freeDailyQuota} 次/日',
                  '大幅提高',
                ),
                _compareRow(context, '基础记录', '✓', '✓'),
                _compareRow(context, '糖尿病管理', '—', '✓'),
                _compareRow(context, '周报', '—', '✓'),
                _compareRow(context, '云同步', '—', '✓'),
              ],
            ),
          ),
          const SizedBox(height: 14),
          if (products == null || !products.canPurchase)
            SectionCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '收费即将开通',
                    style: theme.textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '会员 ${AppConstants.memberMonthlyPriceText} / '
                    '${AppConstants.memberYearlyPriceText}，开通后解锁识别配额大幅提高、'
                    '糖尿病管理、周报与云同步。当前免费版功能照常使用。',
                    style: TextStyle(
                      fontSize: 13.5,
                      height: 1.55,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            )
          else
            for (final BillingProduct product in products.products) ...<Widget>[
              SectionCard(
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            product.name,
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (product.benefitDesc.isNotEmpty) ...<Widget>[
                            const SizedBox(height: 4),
                            Text(
                              product.benefitDesc,
                              style: TextStyle(
                                fontSize: 13,
                                height: 1.5,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                          const SizedBox(height: 6),
                          Text(
                            product.displayPrice,
                            style: TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w800,
                              color: scheme.primary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    FilledButton(
                      onPressed: _buyingProductId == null
                          ? () => unawaited(_buy(product))
                          : null,
                      child: Text(
                        _buyingProductId == product.id ? '下单中…' : '购买',
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
            ],
          const SizedBox(height: 6),
          Text(
            '支付通过 KEpay 收银台完成（支付宝）；支付成功后权益自动到账。'
            '糖尿病管理与周报仅为饮食管理提示，不构成诊断或用药建议。',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  Widget _compareRow(
    BuildContext context,
    String label,
    String free,
    String member,
  ) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: <Widget>[
          Expanded(flex: 3, child: Text(label)),
          Expanded(
            flex: 2,
            child: Text(
              free,
              textAlign: TextAlign.center,
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(
              member,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: scheme.primary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
