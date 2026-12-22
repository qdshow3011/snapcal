package main

import (
	_ "embed"
	"html"
	"net/http"
	"strings"
)

//go:embed admin.html
var adminHTML []byte

func (s *server) handleAdminPage(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	_, _ = w.Write(adminHTML)
}

// handleLanding 正式落地页：文案与下载链接存 app_config，后台「配置中心」可改。
func (s *server) handleLanding(w http.ResponseWriter, r *http.Request) {
	cfg := s.loadConfig()
	get := func(key, def string) string {
		if v := strings.TrimSpace(cfg.Raw[key]); v != "" {
			return html.EscapeString(v)
		}
		return def
	}
	headline := get("landing_headline", "拍一张，记一餐")
	sub := get("landing_subheadline", "拍照识别热量与营养，陪你把每一餐吃明白。")
	iosNote := get("landing_ios_note", "iOS 版通过 TestFlight 内测分发。")
	androidURL := get("landing_android_url", "/downloads/SnapCal-Android-1.1.0.apk")
	windowsURL := get("landing_windows_url", "/downloads/SnapCal-Windows-1.1.0-Setup.exe")
	announcement := ""
	if strings.TrimSpace(cfg.Announcement) != "" {
		announcement = `<div class="notice">` + html.EscapeString(cfg.Announcement) + `</div>`
	}
	page := strings.NewReplacer(
		"{{HEADLINE}}", headline,
		"{{SUB}}", sub,
		"{{IOS_NOTE}}", iosNote,
		"{{ANDROID_URL}}", androidURL,
		"{{WINDOWS_URL}}", windowsURL,
		"{{ANNOUNCEMENT}}", announcement,
	).Replace(landingTemplate)
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	_, _ = w.Write([]byte(page))
}

const landingTemplate = `<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>拍卡记 SnapCal · 拍照记餐食</title>
<meta name="description" content="拍卡记 SnapCal：拍照识别热量与营养，糖尿病碳水管理、血糖记录、饮食周报与云同步。">
<style>
*{box-sizing:border-box}
body{margin:0;font-family:-apple-system,"PingFang SC","Microsoft YaHei",sans-serif;background:#0c1a13;color:#e8f2ec;line-height:1.7}
.wrap{max-width:960px;margin:0 auto;padding:0 20px}
header{padding:20px 0;display:flex;align-items:center;gap:12px}
.logo{width:40px;height:40px;border-radius:11px;background:#1d7a4c;display:flex;align-items:center;justify-content:center}
header .name{font-size:19px;font-weight:700}
header .name span{color:#7fd6a4;font-weight:500;font-size:15px}
.hero{text-align:center;padding:44px 0 30px}
.hero h1{font-size:42px;margin:0 0 14px;line-height:1.25}
.hero p{color:#b7cdc0;font-size:17px;max-width:620px;margin:0 auto}
.notice{margin:22px auto 0;max-width:620px;background:#173325;border:1px solid #2c5240;border-radius:12px;padding:10px 16px;color:#cdeeda}
.features{display:grid;grid-template-columns:repeat(auto-fit,minmax(200px,1fr));gap:16px;padding:34px 0}
.feature{background:#12241a;border:1px solid #1e3628;border-radius:16px;padding:22px}
.feature .icon{width:44px;height:44px;border-radius:12px;background:#1e3a2a;display:flex;align-items:center;justify-content:center;margin-bottom:12px}
.feature h3{margin:0 0 6px;font-size:17px}
.feature p{margin:0;color:#a9c2b2;font-size:14px}
.pricing{background:#12241a;border:1px solid #1e3628;border-radius:16px;padding:26px;margin:6px 0 34px;text-align:center}
.pricing h2{margin:0 0 8px;font-size:22px}
.pricing p{color:#b7cdc0;margin:4px 0}
.pricing .price{color:#7fd6a4;font-weight:700}
.download{text-align:center;padding:8px 0 44px}
.download h2{font-size:24px;margin:0 0 20px}
.dl-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(240px,1fr));gap:16px;text-align:left}
.dl{background:#12241a;border:1px solid #1e3628;border-radius:16px;padding:22px}
.dl h3{margin:0 0 6px}
.dl p{color:#a9c2b2;font-size:14px;margin:0 0 16px}
.btn{display:inline-block;background:#1d7a4c;color:#fff;padding:11px 24px;border-radius:999px;text-decoration:none;font-weight:600}
.btn:hover{background:#238f59}
footer{border-top:1px solid #1e3628;padding:22px 0 34px;color:#8aa695;font-size:14px;text-align:center}
footer a{color:#7fd6a4;margin:0 10px}
@media(max-width:560px){.hero h1{font-size:32px}.hero{padding-top:28px}}
</style>
</head>
<body>
<div class="wrap">
<header>
  <div class="logo"><svg width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="#fff" stroke-width="2" stroke-linecap="round"><path d="M4 8h3l2-3h6l2 3h3v11H4z"/><circle cx="12" cy="13" r="3.5"/></svg></div>
  <div class="name">拍卡记 <span>SnapCal</span></div>
</header>

<section class="hero">
  <h1>{{HEADLINE}}</h1>
  <p>{{SUB}}</p>
  {{ANNOUNCEMENT}}
</section>

<section class="features">
  <div class="feature">
    <div class="icon"><svg width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="#7fd6a4" stroke-width="2" stroke-linecap="round"><path d="M4 8h3l2-3h6l2 3h3v11H4z"/><circle cx="12" cy="13" r="3.5"/></svg></div>
    <h3>拍照识别</h3>
    <p>拍一张餐食照片，AI 估算热量与蛋白质、碳水、脂肪，还能一句话修正份量。</p>
  </div>
  <div class="feature">
    <div class="icon"><svg width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="#7fd6a4" stroke-width="2" stroke-linecap="round"><path d="M12 3c3 4.5 6 8.2 6 11a6 6 0 1 1-12 0c0-2.8 3-6.5 6-11z"/></svg></div>
    <h3>糖尿病碳水管理</h3>
    <p>每餐碳水一目了然，高 GI 食物提醒，帮糖友把主食份量管住。</p>
  </div>
  <div class="feature">
    <div class="icon"><svg width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="#7fd6a4" stroke-width="2" stroke-linecap="round"><path d="M3 12h4l2.5-6 4 12L16 12h5"/></svg></div>
    <h3>血糖记录</h3>
    <p>空腹、餐后、随机血糖随手记，与餐食记录对照着看。</p>
  </div>
  <div class="feature">
    <div class="icon"><svg width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="#7fd6a4" stroke-width="2" stroke-linecap="round"><path d="M4 20V10M10 20V4M16 20v-8M22 20H2"/></svg></div>
    <h3>饮食周报与云同步</h3>
    <p>每周一份饮食小结；记录云端同步，换手机不丢失。</p>
  </div>
</section>

<section class="pricing">
  <h2>免费开始，会员更尽兴</h2>
  <p>免费版：基础记录 + 每日 5 次拍照识别。</p>
  <p>会员 <span class="price">¥18/月</span> 或 <span class="price">¥128/年</span>：识别次数大幅提高，糖尿病管理、血糖记录、周报与云同步全功能。</p>
</section>

<section class="download">
  <h2>下载拍卡记</h2>
  <div class="dl-grid">
    <div class="dl">
      <h3>iOS（TestFlight）</h3>
      <p>{{IOS_NOTE}}</p>
    </div>
    <div class="dl">
      <h3>Android</h3>
      <p>直接下载 APK 安装（v1.1.0），安装时允许「未知来源」即可。</p>
      <a class="btn" href="{{ANDROID_URL}}">下载 Android 版</a>
    </div>
    <div class="dl">
      <h3>Windows</h3>
      <p>下载安装版（v1.1.0），双击安装后即可使用。</p>
      <a class="btn" href="{{WINDOWS_URL}}">下载 Windows 版</a>
    </div>
  </div>
</section>

<footer>
  <a href="/privacy">隐私政策</a>
  <a href="/admin">管理后台</a>
  <div style="margin-top:10px">拍卡记 SnapCal · 营养估算仅供参考，不构成医疗建议</div>
</footer>
</div>
</body>
</html>`

const privacyHTML = `<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>拍卡记 SnapCal · 隐私政策</title>
<style>
body{margin:0;font-family:-apple-system,"PingFang SC","Microsoft YaHei",sans-serif;background:#fff;color:#222;line-height:1.8}
main{max-width:720px;margin:0 auto;padding:32px 20px 64px}
h1{font-size:26px}h2{font-size:18px;margin-top:28px}
.meta{color:#666;font-size:14px}
</style>
</head>
<body>
<main>
<h1>拍卡记 SnapCal 隐私政策</h1>
<p class="meta">更新日期：2026-12-22</p>

<h2>我们收集什么</h2>
<p>拍卡记以离线优先为原则：您的用餐记录（菜品、热量、营养素、备注等）保存在您设备本地。开启云同步后，餐食记录、血糖记录与个人资料（昵称、身体指标、目标等）会同步到我们的服务器，以便您在多台设备间使用；不开启同步则不上传。</p>
<p>当您使用「拍卡记服务器」识别引擎时，App 会把您拍摄的餐食照片发送到我们的服务器，服务器仅将照片转发给第三方 AI 模型服务（Google Gemini 或 OpenAI）进行营养估算，照片不在服务器上保存（不落盘），识别完成后即从内存中释放。</p>

<h2>服务器保存的数据</h2>
<p>为提供免费识别配额与防滥用，服务器会保存以下调用元数据：匿名设备账号标识、调用时间、所用模型、识别成败、耗时与估算费用。开启云同步后，服务器还会保存您同步的餐食、血糖与资料记录。</p>
<p>如果您通过 App 提交意见反馈，我们会保存反馈内容与 App 版本号，用于改进产品。购买会员时，我们会保存订单信息（商品、金额、支付状态与交易号）用于开通权益与对账；支付由支付宝等支付机构处理，我们不接触您的支付密码与银行卡信息。</p>

<h2>第三方服务</h2>
<p>照片识别由 Google Gemini 或 OpenAI 的模型服务完成，照片会传输至上述第三方进行处理，其数据处理方式受各自隐私政策约束。会员支付经开易支付（KEpay）收银台路由至支付宝完成。除此之外，我们不向任何第三方出售或共享您的数据。</p>

<h2>您的选择</h2>
<p>您可以在 App 设置中关闭云同步，或切换为演示模式、自备 API Key 直连识别，此时照片不经过我们的服务器。删除 App 即删除设备本地记录；如需删除服务器上的同步数据，请通过下方邮箱联系我们。</p>

<h2>联系我们</h2>
<p>如对本政策有疑问，请联系：<a href="mailto:czk@workbao.net">czk@workbao.net</a></p>
</main>
</body>
</html>`

func (s *server) handlePrivacy(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	_, _ = w.Write([]byte(privacyHTML))
}
