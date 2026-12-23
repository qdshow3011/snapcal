# 拍卡记 SnapCal

> 拍一张，几秒记一餐。

拍照（或选相册）记餐的 Flutter App：照片压缩后发给多模态视觉模型，返回热量、蛋白质、碳水、脂肪与分项菜品估算；支持「少油」「米饭减半」等补充、一句话 AI 重算、份量倍率、增删改菜品、手动记餐。中文界面，离线优先，记录默认存设备本地。

仓库：<https://github.com/qdshow3011/snapcal> · 服务器：<https://snapcal.workbao.net>（落地页 / 隐私政策 `/privacy` / 管理后台 `/admin`）

## 识别引擎

| 引擎 | 说明 |
| --- | --- |
| **拍卡记服务器（默认）** | 自建 Go 服务器（snapcal.workbao.net）代理识别，设备匿名账号、每日免费配额（默认 5 次）；服务器经 ad3011.getopenhubs.com 管理后台 AI 网关调用视觉模型（token 统一走该后台计量，产品开发规则①），客户端不直连模型厂商、不收集用户模型 Key |
| 演示模式 | 内置示例菜品，不发网络请求，演示记录不计入总量 |

付费统一走开易支付 KEpay（规则③）；SnapCal 不用 VPN（规则②不适用）。
服务端后端网站（规则⑤）：落地页 + `/admin` 后台（看板/用户/订单/商品/食物库/用量/配置中心/反馈/系统），收集用户信息并管理模型/配额/价格/开关配置。

## 结构

- `lib/` 客户端（Riverpod 2，Material 3，零图表依赖）
- `server/` Go 服务器：API + 管理后台 + SQLite，部署见 `server/README.md`
- `ios/`、`android/` 平台壳（Bundle ID / applicationId `net.workbao.snapcal`，应用名「拍卡记」）
- `tool/generate_icons.py` 生成图标与启动图（仓库只存文本，CI 构建前生成 PNG）
- `tool/ci_asc_signing.py` CI 云签名（ASC API 建证书与描述文件）
- `.github/workflows/` CI（格式/分析/测试 + 服务器测试）、`ios-testflight`（手动触发，签名构建并可选上传 TestFlight）、`android-release`（手动触发，APK+AAB）

## 开发

环境：Flutter 3.50.1 / Dart 3.11，iOS 15+，Android minSdk 24；服务器 Go 1.25。

```bash
python3 tool/generate_icons.py   # 先生成图标（需 Pillow）
flutter pub get
flutter analyze && flutter test
flutter run                      # 默认走拍卡记服务器，零配置

cd server && go vet ./... && go test ./...
```

## 发行

- **iOS / TestFlight**：仓库 secrets 配齐 `APPLE_TEAM_ID`、`APP_STORE_CONNECT_KEY_ID`、`APP_STORE_CONNECT_ISSUER_ID`、`APP_STORE_CONNECT_PRIVATE_KEY` 后，Actions 手动运行 `ios-testflight`（勾选 upload 即上传）。前提：App Store Connect 已建 App 记录（Bundle ID `net.workbao.snapcal`；Bundle ID 注册可由 CI 自动完成，App 记录必须在网页建）。无 secrets 时该工作流只做未签名编译检查。
- **Android / Windows**：Actions 手动运行对应工作流，只产出 artifact（发行版不放 GitHub Release），正式包放官网 https://snapcal.workbao.net/downloads/ 。Android 配齐 `ANDROID_KEYSTORE_BASE64` 等 4 个 secrets 出正式签名包，否则 debug 签名（仅供测试）。
- 版本：`pubspec.yaml` 的 `version: 1.0.0+<build>`，工作流可传 build_number 覆盖；App 内版本号带 build 号。

## 隐私

照片仅在点击识别时发送到拍卡记服务器、经统一 AI 网关用于估算，服务器不落盘保存照片，只存调用元数据（时间、模型、用量、费用）；餐食记录默认只存设备本地。详见 <https://snapcal.workbao.net/privacy>。

## 免责声明

AI 营养估算仅供参考，可能存在偏差，不能替代医生或营养师的专业建议；本应用不提供过敏原或医疗诊断信息。
