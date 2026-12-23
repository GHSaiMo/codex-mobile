package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"syscall"
	"time"

	"github.com/gorilla/websocket"
)

type Overview struct {
	Host      string    `json:"host"`
	Connected bool      `json:"connected"`
	Projects  []Project `json:"projects"`
	Chats     []Chat    `json:"chats"`
	// Local diagnostics only. Neither PIDs nor filesystem paths go to the phone.
	pid      int
	endpoint string
	desktop  bool
	account  string
	Scope    string `json:"scope"`
}
type Project struct {
	ID   string `json:"id"`
	Name string `json:"name"`
}
type Chat struct {
	ID      string `json:"id"`
	Title   string `json:"title"`
	Project string `json:"project"`
	Active  bool   `json:"active"`
	Updated int64  `json:"updated"`
	Model   string `json:"model"`
}
type rpc struct {
	ws  *websocket.Conn
	n   int
	pid int
}

func (c *rpc) call(method string, params, result any) error {
	c.n++
	deadline := time.Now().Add(8 * time.Second)
	if method == "plugin/list" {
		c.ws.SetReadLimit(100 << 20)
		deadline = time.Now().Add(18 * time.Second)
	}
	c.ws.SetWriteDeadline(deadline)
	c.ws.SetReadDeadline(deadline)
	if err := c.ws.WriteJSON(map[string]any{"id": c.n, "method": method, "params": params}); err != nil {
		return err
	}
	for {
		var env struct {
			ID     int
			Method string
			Error  json.RawMessage
			Result json.RawMessage
		}
		if err := c.ws.ReadJSON(&env); err != nil {
			return err
		}
		if env.Method != "" || env.ID != c.n {
			continue
		}
		if len(env.Error) > 0 {
			return errors.New("RPC failed")
		}
		if result != nil {
			return json.Unmarshal(env.Result, result)
		}
		return nil
	}
}
func private(path string, mode os.FileMode) bool {
	info, e := os.Stat(path)
	if e != nil || info.Mode()&os.ModeType != mode || info.Mode().Perm()&0077 != 0 {
		return false
	}
	st, ok := info.Sys().(*syscall.Stat_t)
	return ok && st.Uid == uint32(os.Getuid())
}
func dial(path string) (*rpc, error) {
	real, e := filepath.EvalSymlinks(path)
	if e != nil || !private(real, os.ModeSocket) || !private(filepath.Dir(real), os.ModeDir) || !private(filepath.Dir(path), os.ModeDir) {
		return nil, errors.New("not a private endpoint")
	}
	d := websocket.Dialer{HandshakeTimeout: 2 * time.Second, NetDialContext: func(ctx context.Context, network, address string) (net.Conn, error) {
		return (&net.Dialer{}).DialContext(ctx, "unix", real)
	}}
	ws, _, e := d.Dial("ws://localhost/rpc", nil)
	if e != nil {
		return nil, e
	}
	ws.SetReadLimit(32 << 20)
	c := &rpc{ws: ws}
	e = c.call("initialize", map[string]any{"clientInfo": map[string]string{"name": "codex_mobile", "version": "0.2.0"}, "capabilities": map[string]bool{"experimentalApi": true}}, nil)
	if e == nil {
		e = ws.WriteJSON(map[string]string{"method": "initialized"})
	}
	var diag struct{ Process struct{ ID int } }
	if e == nil {
		e = c.call("server/diagnostics", map[string]any{}, &diag)
	}
	if e == nil {
		e = checkPeer(diag.Process.ID, real)
		c.pid = diag.Process.ID
	}
	if e != nil {
		ws.Close()
		return nil, e
	}
	return c, nil
}
func (g *gateway) overview() Overview {
	g.counter.Lock()
	defer g.counter.Unlock()
	if time.Since(g.updated) < 4*time.Second {
		return g.cached
	}
	result := Overview{Host: g.hostname, Projects: []Project{}, Chats: []Chat{}}
	defer func() { g.cached = result; g.updated = time.Now() }()
	paths, _ := filepath.Glob(filepath.Join(g.dir, "run", "run-*", "rpc.sock"))
	sort.SliceStable(paths, func(i, j int) bool {
		a, ea := os.Stat(paths[i])
		b, eb := os.Stat(paths[j])
		return ea == nil && (eb != nil || a.ModTime().After(b.ModTime()))
	})
	control := filepath.Join(filepath.Dir(g.dir), ".codex", "app-server-control", "app-server-control.sock")
	paths = append(paths, control)
	for _, path := range paths {
		c, e := dial(path)
		if e != nil {
			continue
		}
		defer c.ws.Close()
		var projects struct{ Data []projectRecord }
		if c.call("project/list", map[string]int{"limit": 80}, &projects) != nil {
			continue
		}
		var threads struct {
			Data []struct {
				ID, Name, ProjectID, Preview, Cwd string
				UpdatedAt                         int64
				Model                             string
				Status                            struct{ Type string }
			}
		}
		if c.call("thread/list", map[string]any{"limit": 40, "currentAccountOnly": true, "archived": false}, &threads) != nil {
			continue
		}
		result.account = c.accountKey()
		result.Connected = true
		result.pid, result.endpoint, result.desktop = c.pid, path, path != control
		for _, p := range projects.Data {
			result.Projects = append(result.Projects, p.Project)
		}
		for _, t := range threads.Data {
			title := strings.TrimSpace(t.Name)
			if title == "" {
				title = strings.SplitN(strings.TrimSpace(t.Preview), "\n", 2)[0]
			}
			if title == "" {
				title = "未命名对话"
			}
			if runes := []rune(title); len(runes) > 54 {
				title = string(runes[:54]) + "…"
			}
			result.Chats = append(result.Chats, Chat{t.ID, title, projectID(t.ProjectID, t.Cwd, projects.Data), t.Status.Type == "active", t.UpdatedAt, t.Model})
		}
		break
	}
	return result
}

// Only run on a local panel visit. Never forward tool definitions or errors to the LAN.
func (ov Overview) describe() string {
	if !ov.Connected {
		return "未连接共享服务"
	}
	if !ov.desktop {
		return "已连接默认 daemon，尚未确认桌面是否使用它"
	}
	label := fmt.Sprintf("共享桌面 · App Server PID %d", ov.pid)
	c, err := dial(ov.endpoint)
	if err != nil {
		return label + " · 暂时无法核对工具"
	}
	defer c.ws.Close()
	if c.pid != ov.pid {
		return "服务已变化，请刷新"
	}
	var info struct {
		Data []struct {
			Name       string
			Tools      map[string]json.RawMessage
			ToolsError string
		}
	}
	if c.call("mcpServerStatus/list", map[string]any{"limit": 60, "detail": "toolsAndAuthOnly"}, &info) != nil {
		return label + " · 未能读取工具列表"
	}
	for _, row := range info.Data {
		if row.Name == "codex_app" || row.Name == "cua_repl" {
			label += fmt.Sprintf(" · %s %d", row.Name, len(row.Tools))
			if strings.Contains(row.ToolsError, "pipe closed") {
				label += "（管道关闭）"
			}
		}
	}
	return label
}

const gui = "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT"
const cli = "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"

func (g *gateway) launch() {
	g.mu.Lock()
	if g.switching {
		g.mu.Unlock()
		return
	}
	g.switching = true
	g.launchID++
	attempt := g.launchID
	g.note = "请保存工作并用 ⌘Q 退出原桌面，网关将在 15 分钟内等候。"
	g.mu.Unlock()
	go func() {
		msg := "已超过 15 分钟，未启动桌面"
		defer func() {
			g.mu.Lock()
			defer g.mu.Unlock()
			if attempt == g.launchID && g.switching {
				g.switching = false
				g.note = msg
			}
		}()
		clear := 0
		for i := 0; i < 900; i++ {
			g.mu.Lock()
			active := g.switching && attempt == g.launchID
			g.mu.Unlock()
			if !active {
				return
			}
			out, e := exec.Command("/bin/ps", "-ax", "-o", "comm=").Output()
			if e != nil {
				msg = "无法确认原桌面是否已退出，已取消启动"
				return
			}
			if strings.Contains(string(out), gui+"\n") {
				clear = 0
			} else {
				clear++
			}
			if clear < 3 {
				time.Sleep(time.Second)
				continue
			}
			cmd := desktopCommand(g.dir)
			g.mu.Lock()
			if !g.switching || g.launchID != attempt {
				g.mu.Unlock()
				return
			}
			err := cmd.Start()
			g.mu.Unlock()
			if err != nil {
				msg = "桌面未能启动"
				return
			}
			go cmd.Wait()
			msg = "已发起启动。请稍后刷新，确认已连接共享桌面及工具数量。"
			return
		}
	}()
}

func desktopCommand(dir string) *exec.Cmd {
	cmd := exec.Command(gui)
	cmd.Dir = filepath.Dir(dir)
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	for _, entry := range os.Environ() {
		key, _, _ := strings.Cut(entry, "=")
		switch key {
		case "CODEX_APP_SERVER_WS_URL", "CODEX_APP_SERVER_USE_LOCAL_DAEMON", "CODEX_CLI_PATH", "CM_REAL_CODEX", "CM_RUNTIME_DIR":
			continue
		}
		cmd.Env = append(cmd.Env, entry)
	}
	cmd.Env = append(cmd.Env, "CODEX_APP_SERVER_USE_LOCAL_DAEMON=1", "CODEX_CLI_PATH="+filepath.Join(dir, "bin/cm-desktop"), "CM_REAL_CODEX="+cli, "CM_RUNTIME_DIR="+filepath.Join(dir, "run"))
	return cmd
}
