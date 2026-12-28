package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"time"

	qr "github.com/skip2/go-qrcode"
)

type invitation struct {
	Link    string    `json:"link"`
	Expires time.Time `json:"expires"`
}

// Both pairing surfaces use the same single-use code. Reopening the terminal
// must not invalidate an invitation someone is already scanning in the panel.
func (g *gateway) terminalInvite(w http.ResponseWriter, r *http.Request) {
	if r.Header.Get("X-Modex-Client") != "terminal" || r.Header.Get("Origin") != "" {
		http.Error(w, "forbidden", http.StatusForbidden)
		return
	}
	if len(addresses()) == 0 && g.activeRelayURL() == "" {
		http.Error(w, "no LAN", http.StatusServiceUnavailable)
		return
	}
	g.mu.Lock()
	if !time.Now().Before(g.offer.Until) {
		g.offer = grant{random(32), time.Now().Add(5 * time.Minute)}
	}
	ticket := invitation{g.uri(), g.offer.Until}
	g.mu.Unlock()
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(ticket)
}

var errOffline = errors.New("请先安装或重新启动 Modex 网关。如刚安装，请稍后再试")

func localPanel(dir string) (string, error) {
	path := filepath.Join(dir, "panel-url")
	if !private(dir, os.ModeDir) || !private(path, 0) {
		return "", errOffline
	}
	b, err := os.ReadFile(path)
	u, e := url.Parse(string(b))
	if err != nil || e != nil || u.Scheme != "http" || u.Hostname() != "127.0.0.1" || u.Port() == "" || u.User != nil || u.Path == "" || u.RawQuery != "" || u.Fragment != "" {
		return "", errOffline
	}
	return u.String(), nil
}

func requestInvitation(panel string) (invitation, error) {
	var t invitation
	req, err := http.NewRequest(http.MethodPost, panel, strings.NewReader("action=terminal"))
	if err != nil {
		return t, errOffline
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	req.Header.Set("X-Modex-Client", "terminal")
	client := http.Client{Timeout: 5 * time.Second, Transport: &http.Transport{DisableKeepAlives: true}, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	res, err := client.Do(req)
	if err != nil {
		return t, errOffline
	}
	defer res.Body.Close()
	if res.StatusCode == http.StatusServiceUnavailable {
		return t, errors.New("未找到局域网地址，请让电脑和 iPhone 连接同一局域网")
	}
	if res.StatusCode != 200 || json.NewDecoder(io.LimitReader(res.Body, 4096)).Decode(&t) != nil || !strings.HasPrefix(t.Link, "codexmobile://pair?") || !t.Expires.After(time.Now()) {
		return t, errOffline
	}
	return t, nil
}

func runModex(dir string, args []string) error {
	const usage = "modex          扫码配对并打开设备管理页\nmodex open     打开本机管理页\nmodex link     仅在当前终端显示一次性配对链接\nmodex status   检查共享启动设置\nmodex restart  重启 Modex 网关（使 .env 配置生效）\nmodex logs     查看最近的网关诊断日志\nmodex version  显示当前网关版本\nmodex update   检查并更新 Modex 网关（同 modex upgrade）"
	action := ""
	if len(args) > 0 {
		action = args[0]
	}
	switch action {
	case "help", "-h", "--help":
		fmt.Println(usage)
		return nil
	case "version", "-v", "--version":
		return runModexVersion(args[1:], os.Stdout)
	case "update", "upgrade":
		return runModexUpdate(dir, args[1:], os.Stdout, os.Stderr)
	case "restart":
		if len(args) > 1 {
			return errors.New(usage)
		}
		return runModexRestart(dir, os.Stdout, os.Stderr)
	case "logs":
		return runModexLogs(dir, args[1:], os.Stdout)
	case "status":
		if len(args) > 1 {
			return errors.New(usage)
		}
		if windowsHost {
			if err := windowsCommand(dir, "login-status"); err != nil {
				return err
			}
		}
		return (&gateway{dir: dir}).launchCommand("status")
	case "", "open", "link":
		if len(args) > 1 {
			return errors.New(usage)
		}
	default:
		return errors.New(usage)
	}
	panel, err := localPanel(stateDir(dir))
	if err != nil {
		return err
	}
	info, _ := os.Stdout.Stat()
	interactive := info != nil && info.Mode()&os.ModeCharDevice != 0
	if action == "link" && !interactive {
		return errors.New("请在交互式终端中查看配对链接，避免写入日志")
	}
	if action != "open" {
		t, err := requestInvitation(panel)
		if err != nil {
			return err
		}
		if action == "link" {
			fmt.Printf("此链接仅供本人配对，%s 到期，请勿转发。\n%s\n", t.Expires.Format("15:04:05"), t.Link)
			return nil
		}
		if interactive {
			code, err := qr.New(t.Link, qr.Medium)
			if err != nil {
				return err
			}
			fmt.Printf("Modex · 在手机上扫码配对  ·  %s 到期，请勿分享\n\033[30;107m%s\033[0m\n", t.Expires.Format("15:04:05"), code.ToSmallString(true))
		}
		fmt.Println("配对后即可在手机上直接使用，管理页可用于查看或移除已配对设备。")
	}
	if openPanel(panel) != nil {
		return errors.New("请从应用程序打开 Modex 网关")
	}
	return nil
}
