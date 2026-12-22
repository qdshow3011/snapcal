# 拍卡记 SnapCal 服务器

Go 单二进制：客户端 API + 管理后台（内嵌单页）+ 落地页/隐私政策页。SQLite（WAL）存账号、用量、配置、反馈、审计；照片只做内存转发、不落盘，菜品明细不回传服务器。

## 构建

```bash
cd server
go build -o snapcal-server .
# 交叉编译到 Linux 服务器（在本机不是 Linux 时）：
GOOS=linux GOARCH=amd64 go build -o snapcal-server .
```

## 运行与环境变量

| 变量 | 默认 | 说明 |
|---|---|---|
| `SNAPCAL_ADDR` | `127.0.0.1:18090` | 监听地址（只听本机，由 nginx 反代） |
| `SNAPCAL_DB` | `./snapcal.db` | SQLite 文件路径 |
| `GEMINI_API_KEY` | — | Gemini 识别 Key（默认 provider） |
| `OPENAI_API_KEY` | — | OpenAI 识别 Key（provider=openai 时用） |
| `SNAPCAL_ADMIN_USER` | `admin` | 后台管理员用户名 |
| `SNAPCAL_ADMIN_PASSWORD_HASH` | — | 管理员密码 bcrypt 哈希（优先） |
| `SNAPCAL_ADMIN_PASSWORD` | — | 管理员明文密码，启动时哈希（二选一，哈希优先） |
| `SNAPCAL_SESSION_SECRET` | 随机生成 | 后台会话签名密钥；不配则重启后会话失效 |

密钥只放服务器 root-only 环境文件（如 `/etc/snapcal/snapcal.env`，权限 600），不进仓库、不进客户端。生成密码哈希：

```bash
python3 -c "import bcrypt;print(bcrypt.hashpw(b'你的密码',bcrypt.gensalt()).decode())"
# 或用 htpasswd: htpasswd -bnBC 10 "" '你的密码' | tr -d ':\n'
```

未配置模型 Key 时识别接口返回 `upstream_error` 并说明未配置，不返回演示数据。

## 业务规则

- 账号：设备匿名注册，服务器签发 uid + token，token 只存 SHA-256 哈希。
- 配额：默认 30 次/人/天（后台 `daily_free_quota` 可改，用户级 `daily_quota` 覆盖）；日界为北京时间零点。
- **计数口径：请求通过校验并发出上游调用即计数，上游失败也计**（防薅）；校验阶段被拒（封禁/超配额/限流/维护/参数错误）与服务端未配置 Key 不计数。每次识别尝试都写 `usage_events`（含 token 用量与按 `model_prices` 估算的费用）。
- 限流：默认 10 次/分钟/用户（后台 `rate_limit_per_minute`）。
- 输入限长：`image_base64` ≤ 8MB，note/instruction ≤ 500 字，refine 的 previous ≤ 64KB；上游超时 60s。
- 模型：默认 Gemini `gemini-2.5-flash`，后台可切 provider/model，保存即生效；provider 与 model 不匹配时自动回退该 provider 默认模型（gemini→gemini-2.5-flash，openai→gpt-4o-mini）。

## API

客户端（`Authorization: Bearer <token>`）：

- `POST /api/v1/register` `{platform, app_version}` → `{user_id, token, daily_quota, remaining_today}`
- `POST /api/v1/analyze` `{image_base64, mime_type, meal_type, meal_type_label, note}` → AnalysisResult JSON，响应头 `X-Quota-Remaining`
- `POST /api/v1/refine` `{previous, instruction, meal_type, meal_type_label, note, image_base64?, mime_type?}` → 同上
- `GET /api/v1/config`（带 token 含 `remaining_today`）
- `POST /api/v1/feedback` `{content, app_version}` → `{ok:true}`
- `GET /healthz` → `{ok:true, version}`；`GET /` 落地页；`GET /privacy` 隐私政策页

错误统一 `{error:{code,message}}`，code：`unauthorized` / `disabled` / `quota_exceeded` / `rate_limited` / `maintenance` / `version_too_old` / `upstream_error` / `bad_request`。最低版本校验读请求体 `app_version` 或请求头 `X-App-Version`。

后台：`GET /admin` 单页（概览/用户/用量/配置/反馈）；`POST /admin/api/login|logout`，会话 Cookie HttpOnly+Secure+SameSite=Lax，登录失败 10 分钟 5 次锁定；其余 `/admin/api/*` 见代码，所有写操作记 `admin_audit_log`。

## 部署（东京机示例）

1. 二进制放 `/opt/snapcal/snapcal-server`，数据目录 `/var/lib/snapcal/`，环境文件 `/etc/snapcal/snapcal.env`（600，root-only）。
2. systemd：`deploy/snapcal.service` → `/etc/systemd/system/`，`systemctl enable --now snapcal`。
3. nginx：`deploy/snapcal.workbao.net.conf` → sites-available 并启用；证书用 certbot 签发（`certbot --nginx -d snapcal.workbao.net`），DNS A 记录需先指向本机。
4. 探活：`curl https://snapcal.workbao.net/healthz`；接入 Komari 探活同一地址。

## 备份

SQLite 单文件，每日拷贝并同步大阪机、保留 14 天。WAL 模式下用在线备份避免拷到不一致状态：

```bash
sqlite3 /var/lib/snapcal/snapcal.db ".backup /var/backups/snapcal/snapcal-$(date +%F).db"
# 无 sqlite3 CLI 时：先停服务再 cp snapcal.db*（含 -wal/-shm），或用 python3 sqlite3 模块 backup API
```

恢复：停服务 → 用备份文件覆盖 `SNAPCAL_DB` 路径（删掉旧的 `-wal`/`-shm`）→ 启服务。

## 测试

```bash
go vet ./... && go test ./...
```

测试用注入的 fake upstream，不真调 Gemini/OpenAI。
