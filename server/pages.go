package main

import (
	_ "embed"
	"net/http"
)

//go:embed admin.html
var adminHTML []byte

func (s *server) handleAdminPage(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	_, _ = w.Write(adminHTML)
}

const landingHTML = `<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>拍卡记 SnapCal</title>
<style>
body{margin:0;font-family:-apple-system,"PingFang SC","Microsoft YaHei",sans-serif;background:#0f1f18;color:#e8f2ec;display:flex;min-height:100vh;align-items:center;justify-content:center}
main{text-align:center;padding:32px 20px;max-width:560px}
h1{font-size:40px;margin:0 0 8px}
p{color:#b7cdc0;line-height:1.7}
a{color:#7fd6a4}
.links{margin-top:28px;font-size:14px}
.links a{margin:0 10px}
</style>
</head>
<body>
<main>
<h1>拍卡记 SnapCal</h1>
<p>拍一张餐食照片，AI 估算热量与蛋白质、碳水、脂肪，轻松记录每一餐。</p>
<p style="margin-top:28px"><a href="/downloads/SnapCal-Windows-1.0.0.zip" style="display:inline-block;background:#1d7a4c;color:#fff;padding:12px 28px;border-radius:999px;text-decoration:none;font-weight:600">下载 Windows 版 v1.0.0</a></p>
<p style="font-size:13px">便携版，解压后运行 SnapCal.exe，免安装</p>
<div class="links">
<a href="/privacy">隐私政策</a>
<a href="/admin">管理后台</a>
</div>
</main>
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
<p>拍卡记以离线优先为原则：您的用餐记录（菜品、热量、营养素、备注等）默认只保存在您设备本地，不上传到我们的服务器。</p>
<p>当您使用「拍卡记服务器」识别引擎时，App 会把您拍摄的餐食照片发送到我们的服务器，服务器仅将照片转发给第三方 AI 模型服务（Google Gemini 或 OpenAI）进行营养估算，照片不在服务器上保存（不落盘），识别完成后即从内存中释放。</p>

<h2>服务器保存的数据</h2>
<p>为提供免费识别配额与防滥用，服务器会保存以下调用元数据：匿名设备账号标识、调用时间、所用模型、识别成败、耗时与估算费用。服务器不保存您的照片，也不保存菜品明细与用餐记录。</p>
<p>如果您通过 App 提交意见反馈，我们会保存反馈内容与 App 版本号，用于改进产品。</p>

<h2>第三方服务</h2>
<p>照片识别由 Google Gemini 或 OpenAI 的模型服务完成，照片会传输至上述第三方进行处理，其数据处理方式受各自隐私政策约束。除此之外，我们不向任何第三方出售或共享您的数据。</p>

<h2>您的选择</h2>
<p>您可以在 App 设置中切换为演示模式或自备 API Key 直连识别，此时照片不经过我们的服务器。删除 App 即删除设备本地的全部用餐记录。</p>

<h2>联系我们</h2>
<p>如对本政策有疑问，请联系：<a href="mailto:czk@workbao.net">czk@workbao.net</a></p>
</main>
</body>
</html>`

func (s *server) handleLanding(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	_, _ = w.Write([]byte(landingHTML))
}

func (s *server) handlePrivacy(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	_, _ = w.Write([]byte(privacyHTML))
}
