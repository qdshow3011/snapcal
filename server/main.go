// 拍卡记 SnapCal 自建服务器：API + 管理后台 + 落地页/隐私页，单二进制。
package main

import (
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/hex"
	"log"
	"net/http"
	"os"
	"os/signal"
	"strings"
	"sync"
	"syscall"
	"time"

	"golang.org/x/crypto/bcrypt"
	_ "modernc.org/sqlite"
)

const version = "1.1.2"

// beijing 用于配额日界与后台统计的日界（用户以北京时间为主）。
var beijing = time.FixedZone("Asia/Shanghai", 8*3600)

type server struct {
	db            *sql.DB
	dbPath        string
	startedAt     time.Time
	kepayPID      string
	kepayKey      string
	kepayBase     string
	publicBase    string
	stampMu       sync.Mutex
	lastStamp     int64
	aiGatewayBase string
	aiGatewayKey  string
	adminUser     string
	adminHash     []byte // bcrypt
	sessionKey    []byte
	upstream      upstreamFunc
	limiter       *rateLimiter
	loginLimiter  *rateLimiter
	now           func() time.Time
}

func envOr(key, def string) string {
	if v := strings.TrimSpace(os.Getenv(key)); v != "" {
		return v
	}
	return def
}

func main() {
	log.SetFlags(log.LstdFlags | log.Lmsgprefix)
	log.SetPrefix("[snapcal] ")

	addr := envOr("SNAPCAL_ADDR", "127.0.0.1:18090")
	dbPath := envOr("SNAPCAL_DB", "./snapcal.db")

	db, err := openDB(dbPath)
	if err != nil {
		log.Fatalf("打开数据库失败: %v", err)
	}
	defer db.Close()

	s := &server{
		db:            db,
		dbPath:        dbPath,
		startedAt:     time.Now(),
		kepayPID:      strings.TrimSpace(os.Getenv("SNAPCAL_KEPAY_PID")),
		kepayKey:      strings.TrimSpace(os.Getenv("SNAPCAL_KEPAY_KEY")),
		kepayBase:     envOr("SNAPCAL_KEPAY_BASE", "https://pay.getopenhubs.com"),
		publicBase:    strings.TrimRight(envOr("SNAPCAL_PUBLIC_BASE", "https://snapcal.workbao.net"), "/"),
		aiGatewayBase: strings.TrimRight(envOr("SNAPCAL_AI_GATEWAY_BASE", "https://ad3011.getopenhubs.com/v1"), "/"),
		aiGatewayKey:  strings.TrimSpace(os.Getenv("SNAPCAL_AI_GATEWAY_KEY")),
		adminUser:     envOr("SNAPCAL_ADMIN_USER", "admin"),
		limiter:       newRateLimiter(),
		loginLimiter:  newRateLimiter(),
		now:           time.Now,
	}
	s.upstream = s.callUpstream

	// 管理员密码：哈希优先，其次明文 env 启动时哈希。
	if h := strings.TrimSpace(os.Getenv("SNAPCAL_ADMIN_PASSWORD_HASH")); h != "" {
		s.adminHash = []byte(h)
	} else if p := os.Getenv("SNAPCAL_ADMIN_PASSWORD"); p != "" {
		hash, err := bcrypt.GenerateFromPassword([]byte(p), bcrypt.DefaultCost)
		if err != nil {
			log.Fatalf("管理员密码哈希失败: %v", err)
		}
		s.adminHash = hash
		log.Print("警告: 使用 SNAPCAL_ADMIN_PASSWORD 明文 env，建议改用 SNAPCAL_ADMIN_PASSWORD_HASH")
	} else {
		log.Print("警告: 未配置管理员密码（SNAPCAL_ADMIN_PASSWORD_HASH / SNAPCAL_ADMIN_PASSWORD），后台登录将不可用")
	}

	if secret := strings.TrimSpace(os.Getenv("SNAPCAL_SESSION_SECRET")); secret != "" {
		s.sessionKey = []byte(secret)
	} else {
		b := make([]byte, 32)
		if _, err := rand.Read(b); err != nil {
			log.Fatalf("生成会话密钥失败: %v", err)
		}
		s.sessionKey = []byte(hex.EncodeToString(b))
		log.Print("警告: 未配置 SNAPCAL_SESSION_SECRET，已随机生成，重启后后台会话失效")
	}
	if s.aiGatewayKey == "" {
		log.Print("警告: 未配置 SNAPCAL_AI_GATEWAY_KEY（ad3011 网关虚拟密钥），识别接口将返回 upstream_error")
	}

	httpSrv := &http.Server{
		Addr:              addr,
		Handler:           s.routes(),
		ReadHeaderTimeout: 10 * time.Second,
	}

	go func() {
		log.Printf("SnapCal server %s 监听 %s，数据库 %s", version, addr, dbPath)
		if err := httpSrv.ListenAndServe(); err != nil && err != http.ErrServerClosed {
			log.Fatalf("HTTP 服务失败: %v", err)
		}
	}()

	stop := make(chan os.Signal, 1)
	signal.Notify(stop, syscall.SIGINT, syscall.SIGTERM)
	<-stop
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	_ = httpSrv.Shutdown(ctx)
	log.Print("已退出")
}

func openDB(path string) (*sql.DB, error) {
	dsn := "file:" + path + "?_pragma=journal_mode(WAL)&_pragma=busy_timeout(5000)&_pragma=foreign_keys(1)"
	db, err := sql.Open("sqlite", dsn)
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(1)
	if err := db.Ping(); err != nil {
		return nil, err
	}
	if err := migrate(db); err != nil {
		return nil, err
	}
	return db, nil
}
