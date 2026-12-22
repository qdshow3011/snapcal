import 'meal_models.dart';

/// 收费商品（GET /api/v1/products）。
class BillingProduct {
  const BillingProduct({
    required this.id,
    required this.name,
    required this.priceCents,
    this.benefitDesc = '',
    this.kind = '',
  });

  final String id;
  final String name;
  final int priceCents;
  final String benefitDesc;

  /// 如 membership_monthly / membership_yearly / credits，服务器定义。
  final String kind;

  String get priceText {
    final double yuan = priceCents / 100;
    if (yuan == yuan.roundToDouble()) return '¥${yuan.toInt()}';
    return '¥${yuan.toStringAsFixed(2)}';
  }

  /// 周期后缀（按 kind 推断，推断不出则为空）。
  String get periodSuffix {
    final String lower = kind.toLowerCase();
    if (lower.contains('year') || lower.contains('annual')) return '/年';
    if (lower.contains('month')) return '/月';
    return '';
  }

  String get displayPrice => '$priceText$periodSuffix';

  factory BillingProduct.fromJson(Map<String, dynamic> json) {
    return BillingProduct(
      id: jsonToString(json['id'] ?? json['product_id']),
      name: jsonToString(json['name'], fallback: '会员'),
      priceCents: jsonToInt(json['price_cents'] ?? json['priceCents']),
      benefitDesc: jsonToString(json['benefit_desc'] ?? json['benefitDesc']),
      kind: jsonToString(json['kind']),
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'name': name,
      'price_cents': priceCents,
      'benefit_desc': benefitDesc,
      'kind': kind,
    };
  }
}

/// 商品列表响应。
class ProductsResponse {
  const ProductsResponse(
      {required this.billingEnabled, required this.products});

  final bool billingEnabled;
  final List<BillingProduct> products;

  /// 收费未启用或无商品时不可购买（不出现假购买）。
  bool get canPurchase => billingEnabled && products.isNotEmpty;

  factory ProductsResponse.fromJson(Map<String, dynamic> json) {
    final dynamic raw = json['products'];
    final List<BillingProduct> products = <BillingProduct>[];
    if (raw is List) {
      for (final dynamic item in raw) {
        if (item is Map) {
          final BillingProduct product =
              BillingProduct.fromJson(Map<String, dynamic>.from(item));
          if (product.id.isNotEmpty) products.add(product);
        }
      }
    }
    return ProductsResponse(
      billingEnabled:
          jsonToBool(json['billing_enabled'] ?? json['billingEnabled']),
      products: products,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'billing_enabled': billingEnabled,
      'products': products.map((product) => product.toJson()).toList(),
    };
  }
}

/// 当前用户权益（GET /api/v1/me）。
class MeInfo {
  const MeInfo({
    this.isMember = false,
    this.membershipUntil,
    this.credits = 0,
    this.dailyQuota,
  });

  final bool isMember;
  final DateTime? membershipUntil;
  final int credits;

  /// 今日识别配额（服务器口径）；null 未下发。
  final int? dailyQuota;

  /// 会员是否在有效期内（以 membership_until 为准，无到期时间时信 is_member）。
  bool memberActiveAt(DateTime now) {
    if (!isMember) return false;
    final DateTime? until = membershipUntil;
    if (until == null) return true;
    return until.isAfter(now);
  }

  factory MeInfo.fromJson(Map<String, dynamic> json) {
    final int? quota = json['daily_quota'] == null
        ? null
        : jsonToInt(json['daily_quota'], fallback: -1);
    return MeInfo(
      isMember: jsonToBool(json['is_member'] ?? json['isMember']),
      membershipUntil:
          jsonToDate(json['membership_until'] ?? json['membershipUntil']),
      credits: jsonToInt(json['credits']),
      dailyQuota: (quota == null || quota < 0) ? null : quota,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'is_member': isMember,
      'membership_until': membershipUntil?.toIso8601String(),
      'credits': credits,
      'daily_quota': dailyQuota,
    };
  }
}

/// 高级功能门控判定（纯逻辑，便于测试）。
///
/// 规则：收费未启用（billing_enabled=false 或尚未拉到）时全功能开放试运行，
/// 不把用户锁在买不到的功能外；收费启用后，非会员点高级入口走会员引导。
class MembershipGate {
  MembershipGate._();

  static bool canUsePremium({
    required bool? billingEnabled,
    required MeInfo? me,
    required DateTime now,
  }) {
    if (billingEnabled != true) return true;
    return me?.memberActiveAt(now) ?? false;
  }
}
