import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:snapcal/models/app_settings.dart';
import 'package:snapcal/models/diabetes_models.dart';
import 'package:snapcal/models/meal_models.dart';
import 'package:snapcal/services/secure_store.dart';
import 'package:snapcal/services/server_vision_service.dart';
import 'package:snapcal/services/sync_service.dart';

MealEntry meal(
  String id, {
  required DateTime updatedAt,
  bool deleted = false,
  bool isDemo = false,
  String name = '米饭',
  double carbs = 40,
  String? imagePath,
}) {
  return MealEntry(
    id: id,
    createdAt: DateTime(2026, 12, 20, 12),
    updatedAt: updatedAt,
    deleted: deleted,
    isDemo: isDemo,
    imagePath: imagePath,
    mealType: MealType.lunch,
    items: <FoodItem>[
      FoodItem(
        id: '${id}_i',
        name: name,
        portionGrams: 150,
        calories: 200,
        protein: 4,
        carbs: carbs,
        fat: 1,
      ),
    ],
  );
}

void main() {
  group('餐食合并（后写胜出/墓碑）', () {
    final DateTime t1 = DateTime(2026, 12, 20, 12);
    final DateTime t2 = DateTime(2026, 12, 21, 12);

    test('远程较新覆盖本地，保留本地图片路径', () {
      final List<MealEntry> merged = mergeMeals(
        <MealEntry>[
          meal('a', updatedAt: t1, name: '旧', imagePath: '/tmp/a.jpg')
        ],
        <MealEntry>[meal('a', updatedAt: t2, name: '新')],
      );
      expect(merged.single.items.single.name, '新');
      expect(merged.single.imagePath, '/tmp/a.jpg');
    });

    test('本地较新不被远程旧数据覆盖', () {
      final List<MealEntry> merged = mergeMeals(
        <MealEntry>[meal('a', updatedAt: t2, name: '本地新')],
        <MealEntry>[meal('a', updatedAt: t1, name: '远程旧')],
      );
      expect(merged.single.items.single.name, '本地新');
    });

    test('远程墓碑删除本地记录；同刻墓碑优先', () {
      final List<MealEntry> merged = mergeMeals(
        <MealEntry>[meal('a', updatedAt: t1)],
        <MealEntry>[meal('a', updatedAt: t1, deleted: true)],
      );
      expect(merged.single.deleted, isTrue);
    });

    test('本地墓碑不被远程旧记录复活', () {
      final List<MealEntry> merged = mergeMeals(
        <MealEntry>[meal('a', updatedAt: t2, deleted: true)],
        <MealEntry>[meal('a', updatedAt: t1)],
      );
      expect(merged.single.deleted, isTrue);
    });

    test('两边独有记录都保留，演示记录不被覆盖', () {
      final List<MealEntry> merged = mergeMeals(
        <MealEntry>[
          meal('local', updatedAt: t1),
          meal('demo', updatedAt: t1, isDemo: true, name: '演示'),
        ],
        <MealEntry>[
          meal('remote', updatedAt: t1),
          meal('demo', updatedAt: t2, name: '远程'),
        ],
      );
      expect(
          merged.map((e) => e.id).toSet(), <String>{'local', 'remote', 'demo'});
      expect(
        merged.firstWhere((e) => e.id == 'demo').items.single.name,
        '演示',
      );
    });

    test('MealEntry JSON 往返含 updated_at/deleted', () {
      final MealEntry entry = meal('a', updatedAt: t2, deleted: true);
      final MealEntry parsed = MealEntry.fromJson(entry.toJson());
      expect(parsed.updatedAt, t2);
      expect(parsed.deleted, isTrue);
      // 旧数据无 updated_at 时回退 created_at。
      final Map<String, dynamic> old = entry.toJson()
        ..remove('updated_at')
        ..remove('deleted');
      final MealEntry legacy = MealEntry.fromJson(old);
      expect(legacy.updatedAt, legacy.createdAt);
      expect(legacy.deleted, isFalse);
    });
  });

  group('血糖合并与 JSON', () {
    test('后写胜出与墓碑', () {
      final DateTime t1 = DateTime(2026, 12, 20, 8);
      final DateTime t2 = DateTime(2026, 12, 20, 9);
      GlucoseEntry g(DateTime updated, {bool deleted = false, double v = 6}) {
        return GlucoseEntry(
          id: 'g1',
          valueMmol: v,
          kind: GlucoseKind.fasting,
          measuredAt: t1,
          updatedAt: updated,
          deleted: deleted,
        );
      }

      expect(
          mergeGlucose(<GlucoseEntry>[g(t1)], <GlucoseEntry>[g(t2, v: 7)])
              .single
              .valueMmol,
          7);
      expect(
        mergeGlucose(
                <GlucoseEntry>[g(t1)], <GlucoseEntry>[g(t2, deleted: true)])
            .single
            .deleted,
        isTrue,
      );
      final GlucoseEntry parsed = GlucoseEntry.fromJson(g(t2).toJson());
      expect(parsed.kind, GlucoseKind.fasting);
      expect(parsed.toJson()['kind'], 'fasting');
    });
  });

  group('档案/设置合并', () {
    test('远程较新时应用，密钥保留本地', () {
      const AppSettings local = AppSettings(
        geminiApiKey: 'local-key',
        profile: UserProfile(age: 30),
      );
      final SettingsMergeResult result = mergeProfileSettings(
        local: local,
        localProfileUpdatedAtMs: 1766000000000,
        localSettingsUpdatedAtMs: 1766000000000,
        remoteProfile: <String, dynamic>{
          ...const UserProfile(age: 45, diabetesEnabled: true).toJson(),
          'updated_at': 1766000001000,
        },
        remoteSettings: <String, dynamic>{
          ...const AppSettings(carbBudgetGrams: 150).toJson(),
          'updated_at': 1766000001000,
        },
      );
      expect(result.changed, isTrue);
      expect(result.settings.profile.age, 45);
      expect(result.settings.profile.diabetesEnabled, isTrue);
      expect(result.settings.carbBudgetGrams, 150);
      expect(result.settings.geminiApiKey, 'local-key');
      expect(result.profileUpdatedAtMs, 1766000001000);
    });

    test('远程较旧不覆盖本地', () {
      const AppSettings local = AppSettings(profile: UserProfile(age: 30));
      final SettingsMergeResult result = mergeProfileSettings(
        local: local,
        localProfileUpdatedAtMs: 1766000003000,
        localSettingsUpdatedAtMs: 1766000003000,
        remoteProfile: <String, dynamic>{
          ...const UserProfile(age: 45).toJson(),
          'updated_at': 1766000001000,
        },
        remoteSettings: null,
      );
      expect(result.changed, isFalse);
      expect(result.settings.profile.age, 30);
    });
  });

  group('服务器时间解析', () {
    test('毫秒/秒/ISO', () {
      expect(parseServerTimeMs(1766000000000), 1766000000000);
      expect(parseServerTimeMs(1766000000), 1766000000000);
      expect(
        parseServerTimeMs('2026-12-22T00:00:00.000Z'),
        DateTime.utc(2026, 12, 22).millisecondsSinceEpoch,
      );
      expect(parseServerTimeMs(null), isNull);
      expect(parseServerTimeMs('junk'), isNull);
    });
  });

  group('SyncEngine 全流程（mock 服务器）', () {
    Future<
        ({
          SyncEngine engine,
          SyncLocalStore store,
          List<http.Request> requests
        })> setup({
      required Map<String, dynamic> pullResponse,
      bool failPush = false,
    }) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      final SyncLocalStore store = SyncLocalStore(prefs);
      final List<http.Request> requests = <http.Request>[];
      http.Response jsonResponse(Object body, int status) {
        return http.Response.bytes(
          utf8.encode(jsonEncode(body)),
          status,
          headers: <String, String>{
            'content-type': 'application/json; charset=utf-8',
          },
        );
      }

      final MockClient client = MockClient((http.Request request) async {
        requests.add(request);
        if (request.url.path == '/api/v1/register') {
          return jsonResponse(
            <String, dynamic>{'token': 'tok', 'user_id': 'u1'},
            200,
          );
        }
        if (request.url.path == '/api/v1/sync/pull') {
          return jsonResponse(pullResponse, 200);
        }
        if (request.url.path == '/api/v1/sync/push') {
          if (failPush) return jsonResponse(<String, dynamic>{}, 500);
          return jsonResponse(
            <String, dynamic>{
              'server_time': 1766000000000,
              'accepted': 1,
            },
            200,
          );
        }
        return jsonResponse(<String, dynamic>{}, 404);
      });
      final SyncEngine engine = SyncEngine(
        client: SnapCalServerClient(
          client: client,
          secureStore: MemorySecureStore(),
          platform: 'android',
        ),
        store: store,
      );
      return (engine: engine, store: store, requests: requests);
    }

    test('首次同步：本地旧记录合并上传（迁移），水位与标记落盘', () async {
      final DateTime t1 = DateTime(2026, 12, 20, 12);
      final env = await setup(
        pullResponse: <String, dynamic>{
          'meals': <Map<String, dynamic>>[
            meal('remote', updatedAt: t1).toJson(),
          ],
          'profile': <String, dynamic>{},
          'settings': <String, dynamic>{},
          'glucose': <dynamic>[],
          'server_time': 1766000000000,
        },
      );
      expect(env.store.migrated, isFalse);
      final SyncOutcome outcome = await env.engine.sync(
        localEntries: <MealEntry>[
          meal('local-old', updatedAt: t1, imagePath: '/tmp/x.jpg'),
          meal('demo', updatedAt: t1, isDemo: true),
        ],
        localSettings: const AppSettings(),
        localGlucoseAll: const <GlucoseEntry>[],
      );
      expect(
        outcome.entries.map((e) => e.id).toSet(),
        <String>{'local-old', 'remote', 'demo'},
      );
      expect(env.store.migrated, isTrue);
      expect(env.store.lastPullMs, 1766000000000);
      expect(env.store.dirty, isFalse);
      // push 不含演示记录与本地图片路径。
      final http.Request push =
          env.requests.firstWhere((r) => r.url.path == '/api/v1/sync/push');
      final Map<String, dynamic> body =
          jsonDecode(push.body) as Map<String, dynamic>;
      final List<dynamic> meals = body['meals'] as List<dynamic>;
      expect(meals.length, 2);
      expect(
        meals.every((dynamic m) => !(m as Map).containsKey('image_path')),
        isTrue,
      );
      expect(body.containsKey('profile'), isTrue);
      expect(body.containsKey('settings'), isTrue);
      expect(body.containsKey('glucose'), isTrue);
      // pull 首次 since=0。
      final http.Request pull =
          env.requests.firstWhere((r) => r.url.path == '/api/v1/sync/pull');
      expect(pull.url.queryParameters['since'], '0');
    });

    test('同步失败抛错且不写迁移标记（下次重试）', () async {
      final env = await setup(
        pullResponse: <String, dynamic>{
          'meals': <dynamic>[],
          'profile': <String, dynamic>{},
          'settings': <String, dynamic>{},
          'glucose': <dynamic>[],
          'server_time': 1766000000000,
        },
        failPush: true,
      );
      await expectLater(
        env.engine.sync(
          localEntries: const <MealEntry>[],
          localSettings: const AppSettings(),
          localGlucoseAll: const <GlucoseEntry>[],
        ),
        throwsA(isA<Exception>()),
      );
      expect(env.store.migrated, isFalse);
      expect(env.store.lastPullMs, 0);
    });
  });
}
