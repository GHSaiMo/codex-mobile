package main

import (
	"context"
	"crypto/tls"
	_ "embed"
	"encoding/base64"
	"fmt"
	"html/template"
	"log"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"time"

	qr "github.com/skip2/go-qrcode"
)

//go:embed panel.html
var page string

//go:embed modex.png
var logo []byte

var panel = template.Must(template.New("gateway").Parse(page))

var port = "47357"

var gatewayVersion = "0.3.0"

func (g *gateway) control(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Referrer-Policy", "no-referrer")
	w.Header().Set("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; img-src 'self' data:; form-action 'self'; base-uri 'none'; frame-ancestors 'none'")
	if !matches(r.URL.Path, "/"+g.admin) || r.Host != r.Context().Value(http.LocalAddrContextKey).(net.Addr).String() {
		http.NotFound(w, r)
		return
	}
	if r.Method == http.MethodGet && r.URL.Query().Has("logo") {
		w.Header().Set("Content-Type", "image/png")
		w.Write(logo)
		return
	}
	if r.Method == "POST" {
		if orig := r.Header.Get("Origin"); orig != "" && orig != "null" && orig != "http://"+r.Host {
			w.WriteHeader(403)
			return
		}
		r.Body = http.MaxBytesReader(w, r.Body, 1024)
		switch r.PostFormValue("action") {
		case "terminal":
			g.terminalInvite(w, r)
			return
		case "offer":
			g.issue()
		case "stop":
			g.mu.Lock()
			g.offer = grant{}
			g.mu.Unlock()
		case "tailscale":
			if len(r.PostForm["ip"]) != 1 || len(r.PostForm["id"]) != 1 {
				http.Error(w, "缺少设备地址", http.StatusBadRequest)
				return
			}
			if err := g.setTailscaleIP(r.PostFormValue("id"), r.PostFormValue("ip")); err != nil {
				http.Error(w, err.Error(), http.StatusBadRequest)
				return
			}
		case "access":
			if g.grantAccess(r.PostFormValue("id"), access{
				Scope:       r.PostFormValue("scope"),
				MemoryAdmin: r.PostFormValue("memory") == "manage",
				Schedules:   r.PostFormValue("schedules") == "read", ScheduleAdmin: r.PostFormValue("scheduleAdmin") == "manage",
				TerminalCommands: r.PostFormValue("terminals") == "commands", TerminalStop: r.PostFormValue("terminate") == "allow",
				PatchApproval:   r.PostFormValue("patch") == "once",
				Review:          r.PostFormValue("review") == "once",
				Changes:         r.PostFormValue("changes") == "read",
				Goals:           r.PostFormValue("goals") == "manage",
				Workspace:       r.PostFormValue("workspace") == "read",
				Files:           r.PostFormValue("files") == "search",
				SkillAdmin:      r.PostFormValue("skills") == "manage",
				MCPAdmin:        r.PostFormValue("mcpAdmin") == "manage",
				MCPDetails:      r.PostFormValue("mcp") == "details",
				TurnSpeed:       r.PostFormValue("speed") == "turn",
				CockpitQuotas:   r.PostFormValue("cockpit") == "quota",
				AccountSwitch:   r.PostFormValue("accountSwitch") == "allow",
				ResetCredit:     r.PostFormValue("resetCredit") == "allow",
				UsageHistory:    r.PostFormValue("usage") == "history",
				PluginLifecycle: r.PostFormValue("packages") == "manage",
				PluginAdmin:     r.PostFormValue("plugins") == "manage",
				Compact:         r.PostFormValue("compact") == "allow",
			}) != nil {
				http.Error(w, "请刷新后重新选择已连接的桌面对话", 409)
				return
			}
		case "drop":
			if g.revoke(r.PostFormValue("id")) != nil {
				w.WriteHeader(500)
				return
			}
		case "share-on", "share-off":
			action := "enable"
			if r.PostFormValue("action") == "share-off" {
				action = "disable"
			}
			report := g.launchProfile(action)
			if !report.Ready {
				http.Error(w, report.Message, http.StatusConflict)
				return
			}
		case "launch":
			g.launch()
		case "cancel":
			g.mu.Lock()
			g.switching = false
			g.note = "已取消等待"
			g.mu.Unlock()
		}
		http.Redirect(w, r, r.URL.Path, 303)
		return
	}
	if r.Method != "GET" {
		w.WriteHeader(405)
		return
	}
	ov := g.overview()
	diagnostics := ov.describe()
	profile := g.launchProfile("status")
	if !ov.desktop && profile.Active && desktopRunning() {
		diagnostics += restartHint
	}
	g.mu.Lock()
	defer g.mu.Unlock()
	var png template.URL
	relayURL := g.activeRelayURL()
	if time.Now().Before(g.offer.Until) && (len(addresses()) > 0 || relayURL != "") {
		data, err := qr.Encode(g.uri(), qr.Medium, 540)
		if err == nil {
			png = template.URL("data:image/png;base64," + base64.StdEncoding.EncodeToString(data))
		}
	}
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	panel.Execute(w, map[string]any{"Code": png, "Expires": g.offer.Until.Format("15:04:05"), "Peers": g.peers, "Last": g.last, "Live": ov.Connected, "Diagnostics": diagnostics, "Chats": ov.Chats, "Shared": ov.desktop && ov.account != "", "Account": ov.account, "Count": len(ov.Chats), "Host": g.hostname, "IPs": strings.Join(addresses(), " · "), "RelayURL": relayURL, "Note": g.note, "Waiting": g.switching, "Launch": profile, "Windows": windowsHost})
}
func server(h http.Handler) *http.Server {
	return &http.Server{Handler: h, ReadHeaderTimeout: 4 * time.Second, ReadTimeout: 8 * time.Second, WriteTimeout: 25 * time.Second, IdleTimeout: 28 * time.Second, MaxHeaderBytes: 4096}
}
func main() {
	home, e := os.UserHomeDir()
	if e != nil {
		log.Fatal(e)
	}
	dir := filepath.Join(home, ".codex-mobile")
	if strings.EqualFold(strings.TrimSuffix(filepath.Base(os.Args[0]), ".exe"), "modex") {
		if err := runModex(dir, os.Args[1:]); err != nil {
			log.Fatal(err)
		}
		return
	}
	if err := prepareGateway(dir); err != nil {
		log.Fatal("need private gateway directory")
	}
	if len(os.Args) == 2 && os.Args[1] == "diagnose" {
		ov := (&gateway{dir: dir}).overview()
		fmt.Printf("connected=%t sharedDesktop=%t accountReady=%t pid=%d projects=%d threads=%d\n", ov.Connected, ov.desktop, ov.account != "", ov.pid, len(ov.Projects), len(ov.Chats))
		return
	}
	if runtime.GOOS == "windows" && len(os.Args) >= 2 && os.Args[1] == "login" {
		if len(os.Args) != 3 {
			log.Fatal("usage: cmgateway login enable|disable|status")
		}
		if err := windowsCommand(dir, "login-"+os.Args[2]); err != nil {
			log.Fatal(err)
		}
		return
	}
	if runtime.GOOS == "windows" && len(os.Args) == 2 && (os.Args[1] == "prepare" || os.Args[1] == "launch") {
		if err := windowsCommand(dir, os.Args[1]); err != nil {
			log.Fatal(err)
		}
		return
	}
	if len(os.Args) >= 2 && os.Args[1] == "shared-launch" {
		if len(os.Args) != 3 {
			log.Fatal("usage: cmgateway shared-launch enable|disable|status")
		}
		if err := (&gateway{dir: dir}).launchCommand(os.Args[2]); err != nil {
			log.Fatal(err)
		}
		return
	}
	urlFile := filepath.Join(stateDir(dir), "panel-url")
	if len(os.Args) == 2 && os.Args[1] == "open" {
		panelURL, e := localPanel(stateDir(dir))
		if e != nil {
			log.Fatal("gateway not ready")
		}
		if e = openPanel(panelURL); e != nil {
			log.Fatal(e)
		}
		return
	}
	g, identity, e := load(dir)
	if e != nil {
		log.Fatal(e)
	}
	lan, e := net.Listen("tcp4", "0.0.0.0:"+port)
	if e != nil {
		log.Fatal(e)
	}
	local, e := net.Listen("tcp4", "127.0.0.1:0")
	if e != nil {
		log.Fatal(e)
	}
	if tcpAddr, ok := local.Addr().(*net.TCPAddr); ok {
		g.mu.Lock()
		g.localPort = tcpAddr.Port
		g.mu.Unlock()
	}
	if err := save(urlFile, []byte("http://"+local.Addr().String()+"/"+g.admin)); err != nil {
		log.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(stateDir(g.dir), "shared-launch")); err == nil {
		report := g.launchProfile("restore")
		if !report.Ready {
			log.Print(report.Message)
		}
	}
	go g.watchDesktop(context.Background())
	go g.watchNotifications(context.Background())
	go g.watchAttachmentsInbox(context.Background())
	go g.startRelay(context.Background())
	go func() { log.Fatal(server(http.HandlerFunc(g.control)).Serve(local)) }()
	tlsLAN := tls.NewListener(localNets{Listener: lan, g: g}, &tls.Config{MinVersion: tls.VersionTLS13, Certificates: []tls.Certificate{identity}})
	log.Fatal(server(http.HandlerFunc(g.mobile)).Serve(tlsLAN))
}
