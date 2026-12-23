import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:snapcal/features/membership/membership_screen.dart';
import 'package:snapcal/models/billing_models.dart';
import 'package:snapcal/models/server_config.dart';
import 'package:snapcal/providers.dart';

void main() {
  group('商品/权益模型解析', () {
    test('products 解析与价格展示', () {
      final ProductsResponse response =
          ProductsResponse.fromJson(<String, dynamic>{
        'billing_enabled': true,
        'products': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'member_monthly',
            'name': '会员月卡',
            'price_cents': 1800,
            'benefit_desc': '配额大幅提高',
            'kind': 'membership_monthly',
          },
          <String, dynamic>{
            'id': 'member_yearly',
            'name': '会员年卡',
            'price_cents': 12800,
            'benefit_desc': '',
            'kind': 'membership_yearly',
          },
          <String, dynamic>{'id': '', 'name': '无效', 'price_cents': 1},
        ],
      });
      expect(response.billingEnabled, isTrue);
      expect(response.products.length, 2);
      expect(response.products[0].displayPrice, '¥18/月');
      expect(response.products[1].displayPrice, '¥128/年');
      expect(response.canPurchase, isTrue);
    });

    test('billing_enabled=false 或商品为空不可购买', () {
      expect(
        ProductsResponse.fromJson(<String, dynamic>{
          'billing_enabled': false,
          'products': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'm',
              'name': '会员',
              'price_cents': 1800,
              'kind': 'membership_monthly',
            },
          ],
        }).canPurchase,
        isFalse,
      );
      expect(
        ProductsResponse.fromJson(<String, dynamic>{
          'billing_enabled': true,
          'products': <dynamic>[],
        }).canPurchase,
        isFalse,
      );
      expect(
        ProductsResponse.fromJson(<String, dynamic>{}).canPurchase,
        isFalse,
      );
    });

    test('me 解析与会员有效期', () {
      final MeInfo me = MeInfo.fromJson(<String, dynamic>{
        'is_member': true,
        'membership_until': '2027-01-22T00:00:00.000',
        'credits': 3,
        'daily_quota': 100,
      });
      expect(me.isMember, isTrue);
      expect(me.credits, 3);
      expect(me.dailyQuota, 100);
      expect(me.memberActiveAt(DateTime(2026, 12, 22)), isTrue);
      expect(me.memberActiveAt(DateTime(2027, 2, 1)), isFalse);
      final MeInfo free = MeInfo.fromJson(<String, dynamic>{
        'is_member': false,
        'membership_until': null,
        'credits': 0,
        'daily_quota': 5,
      });
      expect(free.memberActiveAt(DateTime(2026, 12, 22)), isFalse);
      expect(free.dailyQuota, 5);
    });
  });

  group('会员门控', () {
    final DateTime now = DateTime(2026, 12, 22);
    test('收费未启用/未知时全功能开放（不锁买不到的功能）', () {
      expect(
        MembershipGate.canUsePremium(
          billingEnabled: false,
          me: const MeInfo(),
          now: now,
        ),
        isTrue,
      );
      expect(
        MembershipGate.canUsePremium(
          billingEnabled: null,
          me: null,
          now: now,
        ),
        isTrue,
      );
    });

    test('收费启用后非会员受限、会员全开、过期受限', () {
      expect(
        MembershipGate.canUsePremium(
          billingEnabled: true,
          me: const MeInfo(isMember: false),
          now: now,
        ),
        isFalse,
      );
      expect(
        MembershipGate.canUsePremium(
          billingEnabled: true,
          me: MeInfo(
            isMember: true,
            membershipUntil: DateTime(2027, 1, 22),
          ),
          now: now,
        ),
        isTrue,
      );
      expect(
        MembershipGate.canUsePremium(
          billingEnabled: true,
          me: MeInfo(
            isMember: true,
            membershipUntil: DateTime(2026, 12, 1),
          ),
          now: now,
        ),
        isFalse,
      );
    });
  });

  group('服务器 config', () {
    test('新字段解析与默认值', () {
      final ServerConfig config = ServerConfig.fromJson(<String, dynamic>{
        'announcement': '新功能上线',
        'min_version': '1.2.0',
        'features': <String, dynamic>{'diabetes': true, 'glucose': false},
        'default_model': 'qwen/qwen4-35b-a3b',
        'daily_quota': 5,
      });
      expect(config.announcement, '新功能上线');
      expect(config.diabetesFeature, isTrue);
      expect(config.glucoseFeature, isFalse);
      expect(config.dailyQuota, 5);
      expect(config.needsUpgrade('1.1.0'), isTrue);
      expect(config.needsUpgrade('1.2.0'), isFalse);
      // 缺字段：功能默认开、无公告、不提示升级。
      final ServerConfig empty = ServerConfig.fromJson(<String, dynamic>{});
      expect(empty.diabetesFeature, isTrue);
      expect(empty.glucoseFeature, isTrue);
      expect(empty.hasAnnouncement, isFalse);
      expect(empty.needsUpgrade('1.1.0'), isFalse);
    });

    test('版本比较', () {
      expect(compareVersions('1.1.0', '1.1.0'), 0);
      expect(compareVersions('1.1.0', '1.2'), -1);
      expect(compareVersions('2.0', '1.9.9'), 1);
      expect(compareVersions('1.1.0+2', '1.1.0'), 0);
    });
  });

  testWidgets('会员中心：收费未启用显示「收费即将开通」且无购买按钮', (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          sharedPreferencesProvider.overrideWithValue(prefs),
        ],
        child: const MaterialApp(home: MembershipScreen()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('会员中心'), findsOneWidget);
    expect(find.text('收费即将开通'), findsOneWidget);
    expect(find.text('购买'), findsNothing);
    expect(find.textContaining('¥18/月'), findsWidgets);
    expect(find.textContaining('5 次/日'), findsWidgets);
  });
}
