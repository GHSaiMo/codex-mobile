package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/gorilla/websocket"
)

type Overview struct {
	MemoryAdmin      bool      `json:"memoryAdmin"`
	Schedules        bool      `json:"schedules"`
	ScheduleAdmin    bool      `json:"scheduleAdmin"`
	TerminalCommands bool      `json:"terminalCommands"`
	TerminalStop     bool      `json:"terminalStop"`
	Host             string    `json:"host"`
	Connected        bool      `json:"connected"`
	Projects         []Project `json:"projects"`
	Chats            []Chat    `json:"chats"`
	// Local diagnostics only. Diagnostic fields are excluded from mobile responses.
	pid             int
	endpoint        string
	desktop         bool
	account         string
	SkillAdmin      bool   `json:"skillAdmin"`
	MCPAdmin        bool   `json:"mcpAdmin"`
	MCPDetails      bool   `json:"mcpDetails"`
	UsageHistory    bool   `json:"usageHistory"`
	PluginLifecycle bool   `json:"pluginLifecycle"`
	PluginAdmin     bool   `json:"pluginAdmin"`
	Compact         bool   `json:"compact"`
	Scope           string `json:"scope"`
	Workspace       bool   `json:"workspace"`
	Documents       bool   `json:"documents"`
	Files           bool   `json:"files"`
	Goals           bool   `json:"goals"`
	PatchApproval   bool   `json:"patchApproval"`
	Changes         bool   `json:"changes"`
	Review          bool   `json:"review"`
	Cursor          string `json:"cursor,omitempty"`
	roots           []projectRecord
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
	observe func(notification)
	ws      *websocket.Conn
	n       int
	pid     int
}

func (c *rpc) call(method string, params, result any) error {
	c.n++
	deadline := time.Now().Add(8 * time.Second)
	if method == "account/usage/read" {
		deadline = time.Now().Add(15 * time.Second)
	}
	if method == "plugin/installed" || method == "plugin/list" {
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
			ID     json.RawMessage
			Method string
			Params json.RawMessage
			Error  json.RawMessage
			Result json.RawMessage
		}
		if err := c.ws.ReadJSON(&env); err != nil {
			return err
		}
		if env.Method != "" {
			if c.observe != nil {
				var n notification
				n.Method = env.Method
				n.ID = env.ID
				if json.Unmarshal(env.Params, &n.Params) == nil {
					c.observe(n)
				}
			}
			continue
		}
		if string(env.ID) != strconv.Itoa(c.n) {
			continue
		}
		if len(env.Error) > 0 {
			if method == "config/value/write" {
				var detail struct {
					Data struct {
						Code string `json:"config_write_error_code"`
					}
				}
				if json.Unmarshal(env.Error, &detail) == nil && detail.Data.Code == "configVersionConflict" {
					return errChanged
				}
			}
			return errors.New("RPC failed")
		}
		if result != nil {
			return json.Unmarshal(env.Result, result)
		}
		return nil
	}
}

// Some CLI builds publish rpc.sock as a symlink into a user-private
// temporary directory. Discovery and dialing must agree on eligible sockets.
func privateSocket(path string) (string, error) {
	real, e := filepath.EvalSymlinks(path)
	if e != nil || !private(real, os.ModeSocket) || !private(filepath.Dir(real), os.ModeDir) || !private(filepath.Dir(path), os.ModeDir) {
		return "", errors.New("not a private endpoint")
	}
	return real, nil
}
func dial(path string) (*rpc, error) {
	real, e := privateSocket(path)
	if e != nil {
		return nil, e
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
		e = checkPeer(diag.Process.ID, real, ws.UnderlyingConn())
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
		// Do not advertise a desktop which exited inside the cache window.
		if g.cached.endpoint == "" || private(g.cached.endpoint, os.ModeSocket) {
			return g.cached
		}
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
		normalizeRoots(projects.Data)
		threads, err := c.browse("", "", false, projects.Data)
		if err != nil {
			continue
		}
		result.roots = projects.Data
		result.Cursor = threads.Cursor
		result.account = c.accountKey()
		result.Connected = true
		result.pid, result.endpoint, result.desktop = c.pid, path, path != control && desktopPeer(c.pid, g.dir)
		for _, p := range projects.Data {
			result.Projects = append(result.Projects, p.Project)
		}
		result.Chats = threads.Chats
		break
	}
	return result
}

// Only run on a local panel visit. Keep this diagnostic call separate from the permission-filtered mobile catalog.
func (ov Overview) describe() string {
	if !ov.Connected {
		return "未连接共享服务"
	}
	if !ov.desktop {
		return unconfirmedBackend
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
