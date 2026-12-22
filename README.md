# 拍卡记 SnapCal

> 拍一张，几秒记一餐。

**拍卡记 SnapCal** 是一款参照 CalBuddy 的拍照记餐 Flutter App：拍一张（或从相册选一张）餐食照片，前端自动压缩到最长边 ≤ 1024px，调用多模态视觉模型，几秒内返回**热量（kcal）、蛋白质（g）、碳水（g）、脂肪（g）**以及分项菜品估算；支持拍照前后补一句「少油」「米饭减半」「只吃一半」，结果页可一键切换份量倍率、增删改菜品、一句话让 AI 重新估算，并保存到今日看板。

- 中文界面（简体），Material 3 浅色 / 深色主题，大字号营养卡片风格
- 离线优先：记录、目标、设置默认全部保存在设备本地
- 四种识别引擎可选：**演示模式**（无需 Key，直接体验全流程）/ **Gemini 直连** / **OpenAI 直连** / **Supabase Edge Function 代理**（上线推荐，Key 不进客户端）
- 零第三方图表依赖：首页热量圆环、历史页近 7 天柱状图均由 `CustomPainter` 手绘
- Riverpod 2 状态管理，模型层严格 `fromJson` / `toJson` 并兼容脏数据与 Markdown fenced JSON

仓库地址：<https://github.com/qdshow3011/SnapCal>

---

## 目录结构

```
snapcal/
├── docs/ci.yml                           # CI 模板（format / analyze / test），启用方式见「GitHub Actions CI」
├── analysis_options.yaml
├── pubspec.yaml                          # Flutter 依赖（Riverpod、http、image_picker 等）
├── README.md
├── lib/
│   ├── main.dart                         # 初始化 SharedPreferences 并注入 ProviderScope
│   ├── app.dart                          # MaterialApp（Material 3、浅/深色自适应）
│   ├── providers.dart                    # Riverpod providers（设置、记录、按日汇总、识别服务）
│   ├── core/
│   │   ├── constants/app_constants.dart  # 应用常量、快捷备注、免责声明、隐私说明
│   │   ├── theme/app_theme.dart          # 浅色/深色主题与营养素配色
│   │   └── utils/
│   │       ├── date_utils.dart           # 日期格式化（中文星期、今天/昨天）
│   │       └── nutrition_calc.dart       # Mifflin-St Jeor BMR/TDEE、三大营养素配比、份量缩放
│   ├── models/
│   │   ├── meal_models.dart              # MealType / FoodItem / MealEntry / MacroTotals /
│   │   │                                 #   DailyTarget / UserProfile / AnalysisResult
│   │   └── app_settings.dart             # RecognitionEngine / AppSettings
│   ├── services/
│   │   ├── nutrition_prompts.dart        # 识餐 & 带补充文字重算 Prompt、JSON 提取
│   │   ├── vision_nutrition_service.dart # 4 种识别引擎实现（见下表）
│   │   ├── image_preprocess_service.dart # 拍照/相册 + 压缩至 ≤1024px / JPEG 70
│   │   └── meal_repository.dart          # MealRepository 接口 + SharedPreferences 本地 JSON 实现
│   └── features/
│       ├── shell/root_shell.dart         # 底部 3 Tab + 首页居中拍照 FAB
│       ├── home/home_screen.dart         # 今日热量圆环、三大营养素进度条、按餐次分组卡片、日期切换
│       ├── capture/capture_screen.dart   # 拍照/相册、快捷标签、一句话输入、压图预览、骨架屏
│       ├── result/meal_result_screen.dart# 大字汇总、置信度、倍率 0.5x–2x、增删改菜品、一句话重算、保存
│       ├── history/history_screen.dart   # 近 7 天热量/蛋白质柱状图 + 按日回看
│       ├── settings/settings_screen.dart # 个人目标与 TDEE、识别引擎与 Key、导出 JSON、隐私说明
│       └── widgets/entry_widgets.dart    # 统一卡片、记录卡片、详情弹层、确认框
├── test/
│   ├── nutrition_calc_test.dart          # BMR/TDEE、三大营养素配比、份量缩放
│   ├── meal_models_test.dart             # JSON 容错解析、合计校验、fenced JSON 提取、导出脱敏
│   ├── vision_demo_test.dart             # 演示引擎：补「少油/米饭减半」、一句话重算
│   └── widget_smoke_test.dart            # 三个 Tab 渲染、结果页缩放与保存（Widget 测试）
└── supabase/
    ├── schema.sql                        # profiles / meal_entries / meal_items + RLS + 匿名转正说明
    └── functions/analyze-meal/index.ts   # Deno Edge Function：转发 Gemini/OpenAI 并校验输出 JSON
```

---

## 快速开始

环境要求：**Flutter 3.24.x（Dart 3.5.x）**，iOS 13+ / Android 21+。

```bash
cd snapcal
flutter pub get

# 1) 生成 iOS / Android 平台壳（本仓库只含 Dart 代码与配置，不含 ios/ android/）
#    先把当前文件提交到 git，再执行；若 create 改写了 README / pubspec 可用 git 还原。
flutter create --platforms=ios,android --org com.snapcal --project-name snapcal .
git checkout -- README.md pubspec.yaml .gitignore analysis_options.yaml docs 2>/dev/null || true

# 2) 运行（默认「演示模式」，无需任何 Key 即可体验完整流程）
flutter run
```

> 也可以先 `flutter create --platforms=ios,android --org com.snapcal /tmp/snapcal_shell && cp -R /tmp/snapcal_shell/ios /tmp/snapcal_shell/android .` 只拷贝平台目录，避免 `flutter create .` 改动已有文件。

### iOS 权限配置（拍照 / 相册）

生成 `ios/Runner/Info.plist` 后，在 `<dict>` 中加入：

```xml
<key>NSCameraUsageDescription</key>
<string>拍卡记需要使用相机拍摄餐食照片，用于估算热量与营养素。</string>
<key>NSPhotoLibraryUsageDescription</key>
<string>拍卡记需要访问相册，选择已有的餐食照片进行估算。</string>
```

### Android 说明

- `image_picker` 在 Android 13+ 使用系统 Photo Picker，无需存储权限；相机由系统相机 Intent 处理。
- `flutter_image_compress` 建议 `android/app/build.gradle` 中 `minSdkVersion 21` 或更高（推荐 24）。

---

## 识别引擎与 API Key 配置

在 App 内 **设置 → 识别引擎** 中切换，选择后点「保存识别设置」。API Key 只写入本机 `SharedPreferences`，不会打包进代码或仓库；导出的本地数据 JSON 会自动清空所有密钥字段。

| 引擎 | 说明 | 需要配置 | 适用场景 |
| --- | --- | --- | --- |
| 🎬 演示模式（默认） | 内置示例菜品，走通完整 UI 与动画流程，结果页明确标注「演示数据」 | 无 | 首次体验、开发调试、无网络 |
| ✨ Gemini 直连 | 客户端直接调用 `generateContent`（多模态 + JSON 模式），默认模型 `gemini-2.5-flash` | Gemini API Key、模型名（可改） | 个人测试、快速验证 |
| 🤖 OpenAI 直连 | 客户端直接调用 Chat Completions（vision + `json_object`），默认模型 `gpt-4o-mini` | OpenAI API Key、模型名（可改） | 备用 / 对比效果 |
| ☁️ Supabase 代理（上线推荐） | 照片发给你的 Edge Function，由服务端转发模型并校验 JSON，模型 Key 永远不进客户端 | Supabase URL、anon key；服务端配置模型 Key | 正式上架、分享给他人使用 |

### 1）Gemini 直连（适合个人测试）

1. 到 [Google AI Studio](https://aistudio.google.com/apikey) 创建 API Key。
2. 设置 → 识别引擎 → 选择「Gemini 直连」，粘贴 Key，模型名保持默认 `gemini-2.5-flash`（或改成你有权限的 Flash 模型），保存。
3. 请求格式：`POST https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent?key=...`，`generationConfig.responseMimeType = application/json`，图片以 `inline_data`（base64）随请求发送。

> 直连模式把 Key 放在手机里，仅适合自用；上架版本请使用 Supabase 代理。若遇到 403 / 429，检查 Key 是否开通该模型、额度是否用尽。

### 2）OpenAI 直连

1. 在 [OpenAI Platform](https://platform.openai.com/api-keys) 创建 API Key。
2. 设置 → 识别引擎 → 选择「OpenAI 直连」，默认模型 `gpt-4o-mini`（也支持 `gpt-4.1-mini` 等视觉模型），保存。

### 3）Supabase Edge Function 代理（生产推荐）

Edge Function 已写好：`supabase/functions/analyze-meal/index.ts`。原始图片不会落地，只做内存转发；返回前会校验并归一化模型 JSON（缺字段补默认值、合计按分项重算）。

```bash
# 安装并登录 Supabase CLI 后，在 supabase 项目目录执行
supabase link --project-ref <your-project-ref>

# 1) 建表 + RLS（也可直接把 supabase/schema.sql 贴进 Dashboard → SQL Editor 执行）
supabase db push

# 2) 部署 Edge Function
supabase functions deploy analyze-meal

# 3) 写入服务端密钥（模型 Key 只存在这里）
supabase secrets set VISION_PROVIDER=gemini GEMINI_API_KEY=sk-你的key
# 可选：
supabase secrets set GEMINI_MODEL=gemini-2.5-flash
# 或改用 OpenAI：supabase secrets set VISION_PROVIDER=openai OPENAI_API_KEY=sk-... OPENAI_MODEL=gpt-4o-mini
```

然后在 App **设置 → 识别引擎 → Supabase 代理** 填入：

- Supabase Project URL：`https://<your-project-ref>.supabase.co`
- Supabase anon key：Dashboard → Project Settings → API 中的 `anon public` key

请求契约（客户端 `SupabaseProxyVisionService` 与 Edge Function 已对齐）：

```jsonc
// POST {SUPABASE_URL}/functions/v1/analyze-meal
// Headers: Authorization: Bearer <anon key>, apikey: <anon key>, Content-Type: application/json
{
  "mode": "analyze",              // 或 "refine"
  "imageBase64": "<JPEG base64>", // refine 时可省略（仍会带上原图，便于对照）
  "mimeType": "image/jpeg",
  "mealType": "lunch",
  "mealTypeLabel": "午餐",
  "note": "少油；米饭减半",
  // refine 额外字段：
  "previous": { /* 上一版 AnalysisResult JSON */ },
  "instruction": "米饭只吃了一半"
}
```

响应即 `AnalysisResult` JSON（见下文数据结构）。Edge Function 会自动读取网关校验过的 JWT，配合 `schema.sql` 中的 RLS 即可按 `auth.uid()` 隔离用户数据。

### 数据库与匿名登录转正式账号

`supabase/schema.sql` 包含三张表与完整 RLS：

- `profiles`：身体信息、目标、每日目标（`id = auth.uid()`）
- `meal_entries`：一餐（`meal_type`、`eaten_at`、`note`、`confidence`、`health_tip`、`source`、`image_path`）
- `meal_items`：分项菜品（通过 `entry_id` 归属，RLS 用 `exists` 校验所属 entry 的 `user_id`）

新用户（含 `supabase.auth.signInAnonymously()` 匿名登录）会由触发器自动建档。匿名用户一开始就有真实的 `auth.uid()`，之后用 `linkIdentity` 绑定邮箱 / Apple 时 uid 不变，已有记录归属自动保留、无需迁移。App 当前默认本地存储（`LocalJsonMealRepository`）；接入 Supabase 时只需新增一个 `MealRepository` 的远端实现并在 `mealRepositoryProvider` 中替换，界面层无需改动。

---

## 数据结构与 AI 输出契约

`lib/models/meal_models.dart` 定义了全部模型，`AnalysisResult.fromJson` 做了以下容错：

- 同时接受 `snake_case` 与 `camelCase` 字段（`protein` / `protein_g`、`total_calories` / `totalCalories` 等）
- 字符串数字（`"180g"`、`"约 215 千卡"`）、空值、负数自动处理
- 缺少 `calories` 时按 `蛋白质×4 + 碳水×4 + 脂肪×9` 估算
- 置信度支持 `0–1` 与 `0–100` 两种写法，统一归一化到 `0–1`
- 合计以 `items` 分项之和为准；若模型给的 `total_*` 与分项之和偏差超过 15%，会下调置信度并写入 `note`
- 模型返回 Markdown 代码块（```` ```json ... ``` ````）或前后带说明文字时，`NutritionPrompts.extractJsonObject` 会自动剥离并截取 JSON 对象

模型应输出的 JSON：

```json
{
  "items": [
    {
      "name": "米饭 1 碗",
      "portion_grams": 150,
      "calories": 174,
      "protein": 3.9,
      "carbs": 38.7,
      "fat": 0.4,
      "confidence": 0.85
    },
    {
      "name": "烹调油（估算）",
      "portion_grams": 12,
      "calories": 108,
      "protein": 0,
      "carbs": 0,
      "fat": 12,
      "confidence": 0.6
    }
  ],
  "total_calories": 282,
  "total_protein": 3.9,
  "total_carbs": 38.7,
  "total_fat": 12.4,
  "confidence": 0.78,
  "health_tip": "这餐油脂偏高，下一餐试试清蒸或水煮。",
  "note": "份量按常见外卖盒估算，米饭实际重量可能有 ±20% 偏差。"
}
```

Prompt 要点（`lib/services/nutrition_prompts.dart` 与 Edge Function 保持一致）：

1. 只输出 JSON，不要 Markdown 围栏或多余文字
2. 按「一道菜一项」拆分 `items`
3. **区分可见食材与中餐烹调油**：煎炒炸红烧类默认单独估算「烹调油（估算）」；用户说「少油 / 清淡 / 水煮 / 清蒸」时不再额外加油
4. 用户补充文字（少油、米饭减半、只吃一半、外食重油等）必须体现在结果里
5. 热量与三大营养素需符合 4/4/9 kcal/g 常识，`total_*` 等于分项之和
6. `confidence` 0–1；`health_tip` ≤ 30 个汉字，不做医疗诊断
7. 提供 `buildRefinePrompt`：带上一版 JSON + 用户新要求重新估算

---

## 本地存储与隐私

- 默认离线优先：`SharedPreferences` 中存 3 个 key（`snapcal.entries.v1` / `snapcal.settings.v1` / 种子标记），均为 JSON 字符串；餐食缩略图存 App 文档目录 `meal_images/<entry-id>.jpg`
- 仅在你点击「开始识别」时，压缩后的 JPEG（≤1024px，质量 70）与补充文字才会发给你选择的引擎
- 演示模式不发任何网络请求
- 设置 → 本地数据 →「导出本地数据 (JSON)」可查看并复制全部记录与设置（**自动剔除所有 API Key**）
- 「清空本地记录」会删除全部记录与本地图片，但保留个人目标设置

---

## GitHub Actions CI

> **模板暂存位置**：首次推送时账号未开通 workflows 权限（GitHub 拒绝推送含 `.github/workflows/*` 的提交），因此 CI 配置模板暂存在 `docs/ci.yml`，提交历史中不包含 `.github/workflows/ci.yml`。如需启用 CI，只需在仓库根目录执行 `mkdir -p .github/workflows && mv docs/ci.yml .github/workflows/ci.yml` 并提交推送即可。

`docs/ci.yml`（启用后为 `.github/workflows/ci.yml`）已配置：push 到 `main` / `master` 以及所有 PR 时，在 `ubuntu-latest` 上使用 `subosito/flutter-action@v2`（固定 Flutter `3.24.5`）：

1. `flutter pub get`
2. `dart format --output=none --set-exit-if-changed lib test`
3. `flutter analyze`
4. `flutter test`

本地已用 Flutter 3.24.5 跑通以上全部步骤（`flutter analyze` 0 issue，38 个测试全部通过）。

---

## 打包上架与 TestFlight

> 本仓库目前只有 Dart 代码与配置，尚无 `ios/` / `android/` 壳与签名资料，请先按「快速开始」生成平台目录。

1. **Apple Developer / App Store Connect**：创建 App ID（Bundle ID 例如 `com.snapcal.app`），在 App Store Connect 新建 App（名称「拍卡记」或「SnapCal」）。
2. **Xcode 配置**：打开 `ios/Runner.xcworkspace` → Runner → Signing & Capabilities 选择你的 Team，把 Bundle Identifier 改为你的 App ID；确认 `Info.plist` 已加相机与相册权限文案；`ios/Podfile` 平台版本 ≥ 13.0。
3. **构建 IPA**：
   ```bash
   flutter build ipa --release
   # 产物：build/ios/ipa/*.ipa（同时在 build/ios/archive 生成 .xcarchive）
   ```
   也可以用 Xcode 打开 `ios/Runner.xcworkspace` → Product → Archive → Distribute App。
4. **上传 TestFlight**：用 Xcode Organizer 或 Transporter 上传 `.ipa` 到 App Store Connect → TestFlight；等待「处理完成」后添加内部测试员（或外部测试组并提交 Beta 审核）。
5. **Android 可选**：`flutter build appbundle --release`，首次需配置 `android/key.properties` 与签名 keystore（已被 `.gitignore` 忽略，不会误提交）。
6. **上架前建议**：把设置里的识别引擎切换为 **Supabase 代理**，确保模型 Key 不出现在客户端包内；并在 App Store 隐私说明中声明「餐食照片会发送到识别服务用于估算，不做人脸/身份识别」。

---

## V2 规划（MVP 暂未包含）

- 常用餐一键复用、中餐 / 外卖高频菜品库
- 条形码扫描（Open Food Facts）与包装食品营养标签
- Apple Health 步数与运动抵扣、桌面 Widget、周报与体重趋势
- 搭子 / 双人打卡（CalBuddy 国际版增长亮点）
- 订阅付费墙 / 免费次数限制
- 直接把 `LocalJsonMealRepository` 替换为 `SupabaseMealRepository`（schema 与 RLS 已就绪）

---

## 免责声明

AI 营养估算仅供参考，可能存在偏差，不能替代医生或营养师的专业建议；本应用不提供过敏原或医疗诊断信息。照片无法准确反映隐形烹调油、精确克重与全部配料，请结合实际情况手动调整。
