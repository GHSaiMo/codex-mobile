package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strings"
	"time"
)

type wire map[string]any
type entry struct {
	ask      []asyncQuestion
	answered []questionAnswer
	Changes  bool       `json:"changes,omitempty"`
	Images   []imageRef `json:"images,omitempty"`
	ID       string     `json:"id"`
	Role     string     `json:"role"`
	Text     string     `json:"text"`
	Status   string     `json:"status,omitempty"`
}
type turn struct {
	ID        string  `json:"id"`
	Status    string  `json:"status"`
	StartedAt int64   `json:"startedAt"`
	Items     []entry `json:"items"`
}
type history struct {
	Turns  []turn `json:"turns"`
	Cursor string `json:"cursor"`
}
type rawTurn struct {
	ID, Status string
	StartedAt  int64
	Items      []json.RawMessage
	Error      *struct{ Message string }
}

func display(raw json.RawMessage, turnID string) (entry, bool) {
	var it struct {
		Delivery                                                 string
		Questions                                                []asyncQuestion
		ID, Type, Text, Status, Tool, Server, Name, Query, Phase string
		Path, SavedPath, FileID, Result                          string
		Content                                                  json.RawMessage
		Changes                                                  []json.RawMessage
		CommandActions                                           []struct{ Type string }
	}
	if json.Unmarshal(raw, &it) != nil || it.ID == "" {
		return entry{}, false
	}
	e := entry{ID: it.ID, Role: "activity", Status: it.Status}
	switch it.Type {
	case "userMessage":
		var parts []struct {
			Type, Text, Name, URL string
			ImageRef              *imageRef
		}
		if json.Unmarshal(it.Content, &parts) != nil {
			return entry{}, false
		}
		var lines []string
		for index, p := range parts {
			switch p.Type {
			case "text":
				if strings.TrimSpace(p.Text) != "" {
					lines = append(lines, strings.TrimRight(p.Text, " \t\r\n"))
				}
			case "skill", "mention":
				if name := strings.TrimSpace(p.Name); name != "" {
					lines = append(lines, name)
				}
			case "image", "localImage":
				if p.Type == "image" && p.ImageRef != nil && p.ImageRef.ItemID == it.ID && p.ImageRef.TurnID == turnID && p.ImageRef.valid() {
					e.Images = append(e.Images, *p.ImageRef)
					continue
				}
				// Small images can remain inline even with deferImages. The
				// read endpoint indexes the original content array including text.
				if p.Type == "image" && p.ImageRef == nil && len(p.URL) <= 14<<20 && (strings.HasPrefix(p.URL, "data:image/jpeg;base64,") || strings.HasPrefix(p.URL, "data:image/png;base64,")) {
					ref := imageRef{TurnID: turnID, ItemID: it.ID, Index: index}
					if ref.valid() {
						e.Images = append(e.Images, ref)
						continue
					}
				}
				lines = append(lines, "[图片]")
			case "audio", "localAudio":
				lines = append(lines, "[音频]")
			}
		}
		e.Role = "user"
		e.Text = strings.TrimRight(strings.Join(lines, "\n"), " \t\r\n")
		if e.answered = parseAnswers(e.Text); len(e.answered) > 0 {
			var answers []string
			for _, a := range e.answered {
				answers = append(answers, strings.TrimRight(a.Answer, " \t\r\n"))
			}
			e.Text = strings.TrimRight(strings.Join(answers, "\n"), " \t\r\n")
		}
	case "agentMessage":
		e.Role = "assistant"
		e.Text = it.Text
		if it.Delivery == "async" && len(it.Questions) > 0 {
			e.ask = it.Questions
			var lines []string
			for _, q := range it.Questions {
				if q.IsSecret {
					return entry{}, false
				}
				lines = append(lines, q.Title)
				for _, o := range q.Options {
					lines = append(lines, "- "+o)
				}
			}
			e.Text = strings.Join(lines, "\n")
		}
	case "plan":
		e.Role = "plan"
		e.Text = it.Text
	case "commandExecution":
		e.Text = commandActionLabel(it.CommandActions)
	case "imageView":
		e.Text = "查看图像"
		if it.Path != "" {
			ref := imageRef{TurnID: turnID, ItemID: it.ID, Index: 0, SourceKey: "imageView"}
			if ref.valid() {
				e.Images = []imageRef{ref}
			}
		}
	case "imageGeneration":
		e.Text = "生成图像"
		if it.FileID != "" || it.Result != "" {
			ref := imageRef{TurnID: turnID, ItemID: it.ID, Index: 0}
			if ref.valid() {
				e.Images = []imageRef{ref}
			}
		} else if it.SavedPath != "" {
			ref := imageRef{TurnID: turnID, ItemID: it.ID, Index: 0, SourceKey: "imageGeneration"}
			if ref.valid() {
				e.Images = []imageRef{ref}
			}
		}
	case "sleep":
		e.Text = "等待"
	case "webSearch":
		e.Text = "搜索网页"
	case "fileChange":
		e.Changes = len(it.Changes) > 0
		e.Text = fmt.Sprintf("%d 个文件改动", len(it.Changes))
		switch it.Status {
		case "declined":
			e.Text += " · 已拒绝"
		case "failed":
			e.Text += " · 未应用"
		case "inProgress":
			e.Text += " · 处理中"
		case "completed":
			e.Text += " · 已应用"
		}
	case "mcpToolCall":
		e.Text = it.Server + " · " + it.Tool
	case "dynamicToolCall":
		e.Text = it.Tool
	case "contextCompaction":
		e.Role = "compaction"
		e.Text = "压缩上下文"
	case "collabAgentToolCall", "subAgentActivity":
		e.Text = "子代理任务"
	default:
		return entry{}, false
	}
	return e, e.Text != "" || len(e.Images) > 0
}

func commandActionLabel(actions []struct{ Type string }) string {
	if len(actions) == 0 {
		return "运行命令"
	}
	first := actions[0].Type
	for _, act := range actions[1:] {
		if act.Type != first {
			return "运行命令"
		}
	}
	switch first {
	case "read":
		return "读取文件"
	case "listFiles":
		return "浏览目录"
	case "search":
		return "搜索代码"
	default:
		return "运行命令"
	}
}
func (t rawTurn) view() turn {
	v := turn{ID: t.ID, Status: t.Status, StartedAt: t.StartedAt, Items: []entry{}}
	for _, it := range t.Items {
		if e, ok := display(it, t.ID); ok {
			v.Items = append(v.Items, e)
		}
	}
	if t.Error != nil {
		v.Items = append(v.Items, entry{ID: t.ID + "-error", Role: "error", Text: "本轮执行失败，请在电脑上查看详情。"})
	}
	return v
}
func (c *rpc) history(id, cursor string) (history, error) {
	if len(cursor) > 4096 {
		return history{}, errInput
	}
	p := wire{"threadId": id, "limit": 12, "itemsView": "full", "sortDirection": "desc", "deferImages": true}
	if cursor != "" {
		p["cursor"] = cursor
	}
	var page struct {
		Data       []rawTurn
		NextCursor string
	}
	if err := c.call("thread/turns/list", p, &page); err != nil {
		return history{}, err
	}
	h := history{Turns: []turn{}, Cursor: page.NextCursor}
	for i := len(page.Data) - 1; i >= 0; i-- {
		h.Turns = append(h.Turns, page.Data[i].view())
	}
	return h, nil
}
func (c *rpc) resume(tid string) error {
	_, err := c.resumeSettings(tid)
	return err
}

type action struct {
	Speed                                                       *turnSpeed
	Goal                                                        *goalChange
	Mode                                                        *modeChange
	Reply                                                       *reviewReply
	Images                                                      [][]byte
	Skills                                                      []string
	Schedule                                                    *suggestion
	Kind, Thread, Turn, RequestID, Text, Model, Effort, Project string
	Entry, Version                                              string
}
type response struct {
	NeedsLogin bool   `json:"needsLogin,omitempty"`
	Thread     string `json:"thread"`
	Turn       string `json:"turn"`
}

func (a action) validate() error {
	if err := a.validateSpeed(); err != nil {
		return err
	}
	if a.Model != "" && !modelName(a.Model) {
		return errInput
	}
	if a.Mode != nil && (a.Kind != "start" || !validMode(a.Mode.From) || !validMode(a.Mode.To) || a.Mode.From == a.Mode.To) {
		return errInput
	}
	if len(a.RequestID) < 16 || len(a.RequestID) > 100 || len(a.Text) > 64000 || len(a.Model) > 150 || len(a.Thread) > 150 || len(a.Turn) > 150 || len(a.Project) > 150 {
		return errInput
	}
	if a.memoryChange() {
		return a.validateMemory()
	}
	if a.scheduleChange() || a.Kind == "schedule" || a.Schedule != nil {
		return a.validateSchedule()
	}
	if a.Kind == "stopTerminal" {
		if a.Thread == "" || len(a.Entry) != 64 || len(a.Version) != 64 || a.Turn != "" || a.Text != "" || a.Effort != "" || a.Project != "" || a.Model != "" || a.Schedule != nil || a.Reply != nil || a.Goal != nil || len(a.Skills) > 0 || len(a.Images) > 0 {
			return errInput
		}
		return nil
	}
	if a.pluginChange() {
		return a.validatePlugin()
	}
	if a.Kind == "compact" {
		if a.Thread == "" || a.Turn == "" || a.Text != "" || a.Entry != "" || a.Version != "" || a.Model != "" || a.Project != "" || a.Effort != "" || a.Reply != nil || a.Goal != nil || a.Schedule != nil || len(a.Images) != 0 || len(a.Skills) != 0 {
			return errInput
		}
		return nil
	}
	if a.skillChange() || a.mcpChange() {
		if len(a.Entry) != 64 || len(a.Version) != 64 || a.Turn != "" || a.Text != "" || a.Model != "" || a.Project != "" || a.Effort != "" || a.Reply != nil || a.Goal != nil || a.Schedule != nil || len(a.Images) != 0 || len(a.Skills) != 0 {
			return errInput
		}
		return nil
	}
	if a.Kind == "fork" {
		if a.Thread == "" || a.Turn == "" || a.Model != "" || a.Project != "" || a.Text != "" || a.Effort != "" || a.Entry != "" || a.Version != "" || a.Reply != nil || a.Schedule != nil || a.Goal != nil || len(a.Skills) > 0 || len(a.Images) > 0 {
			return errInput
		}
		return nil
	}
	if a.Kind == "goal" || a.Goal != nil {
		if a.Kind != "goal" || a.Goal == nil || a.Thread == "" || a.Turn != "" || a.Model != "" || a.Effort != "" || a.Text != "" || a.Entry != "" || a.Version != "" || a.Project != "" || len(a.Images) > 0 || len(a.Skills) > 0 || a.Reply != nil || a.Schedule != nil || !a.Goal.valid() {
			return errInput
		}
		return nil
	}
	if a.Kind == "review" || a.Reply != nil {
		if a.Kind != "review" || a.Reply == nil || len(a.Reply.ID) != 64 || len(a.Reply.Version) != 64 || a.Thread == "" || a.Turn == "" || a.Text != "" || a.Model != "" || a.Project != "" || a.Schedule != nil || len(a.Images) > 0 || len(a.Skills) > 0 || a.Entry != "" || a.Version != "" || a.Effort != "" {
			return errInput
		}
		return nil
	}
	if len(a.Images) > 0 {
		if len(a.Images) > 3 || (a.Kind != "start" && a.Kind != "steer" && a.Kind != "standalone" && a.Kind != "create") {
			return errInput
		}
		for _, data := range a.Images {
			if !supportedImage(data, true) {
				return errInput
			}
		}
	}
	if len(a.Skills) > 0 {
		if len(a.Skills) > 8 || (a.Kind != "start" && a.Kind != "steer" && a.Kind != "enqueue") {
			return errInput
		}
		for _, key := range a.Skills {
			if len(key) != 64 {
				return errInput
			}
		}
	}
	if a.organize() {
		if a.Thread == "" || a.Turn != "" || a.Entry != "" || a.Version != "" || a.Model != "" || a.Effort != "" || len(a.Text) > 512 {
			return errInput
		}
		if a.Kind == "moveProject" {
			if a.Text != "" {
				return errInput
			}
			return nil
		}
		if a.Project != "" || (a.Kind == "rename") != (strings.TrimSpace(a.Text) != "") {
			return errInput
		}
		return nil
	}
	if a.queueChange() {
		return a.validateQueue()
	}
	if a.Entry != "" || a.Version != "" {
		return errInput
	}
	switch a.Kind {
	case "interrupt", "steer":
		if a.Turn == "" || a.Thread == "" || a.Model != "" || a.Effort != "" {
			return errInput
		}
	case "start":
		if a.Thread == "" {
			return errInput
		}
	case "standalone":
		if a.Thread != "" || a.Turn != "" || a.Project != "" {
			return errInput
		}
	case "create":
		if a.Thread != "" || a.Turn != "" || a.Project == "" {
			return errInput
		}
	default:
		return errInput
	}
	if a.Kind != "interrupt" && len(a.Images) == 0 && strings.TrimSpace(a.Text) == "" {
		return errInput
	}
	if a.Effort != "" && !effortName(a.Effort) {
		return errInput
	}
	return nil
}
func (a action) check(current rawTurn) error {
	if a.Kind == "compact" && (current.ID == "" || current.Status == "inProgress" || !canCompactAfter(current.view())) {
		return errChanged
	}
	if current.ID != a.Turn {
		return errChanged
	}
	if a.Kind == "editQueued" || a.Kind == "deleteQueued" || a.queueMove() {
		return nil
	}
	live := current.Status == "inProgress"
	if live != (a.Kind == "steer" || a.Kind == "interrupt" || a.Kind == "enqueue") {
		return errChanged
	}
	return nil
}

// Do not retry a mutation after a timeout. A client-generated ID also guards
// against a second submission of the same request during connection recovery.
func (g *gateway) claim(key string) bool {
	now := time.Now()
	if g.requests == nil {
		g.requests = map[string]time.Time{}
	}
	for id, t := range g.requests {
		if now.After(t) {
			delete(g.requests, id)
		}
	}
	if _, seen := g.requests[key]; seen || len(g.requests) > 4096 {
		return false
	}
	g.requests[key] = now.Add(15 * time.Minute)
	return true
}
func (g *gateway) mutate(device string, a access, req action) (response, error) {
	var reply response
	if err := req.validate(); err != nil {
		return reply, err
	}
	if g.access(device) != a || !a.permits(req.Thread) {
		return reply, errDenied
	}
	if req.Speed != nil && (a.Scope != "*" || !a.TurnSpeed) {
		return reply, errDenied
	}
	if req.pluginChange() && !req.pluginAllowed(a) {
		return reply, errDenied
	}
	if req.mcpChange() && (a.Scope != "*" || !a.MCPAdmin) {
		return reply, errDenied
	}
	if req.memoryChange() && (a.Scope != "*" || !a.MemoryAdmin) {
		return reply, errDenied
	}
	if req.scheduleChange() && (a.Scope != "*" || !a.ScheduleAdmin || !a.Schedules) {
		return reply, errDenied
	}
	if req.Kind == "stopTerminal" && (!a.TerminalStop || !a.TerminalCommands) {
		return reply, errDenied
	}
	if req.Kind == "compact" && !a.Compact {
		return reply, errDenied
	}
	if req.skillChange() && (a.Scope != "*" || !a.SkillAdmin) {
		return reply, errDenied
	}
	if req.Kind == "fork" && a.Scope != "*" {
		return reply, errDenied
	}
	if req.Kind == "goal" && !a.Goals {
		return reply, errDenied
	}
	if req.Kind == "review" && !req.Reply.async() && !a.canReply(req.Reply) {
		return reply, errDenied
	}
	if len(req.Skills) > 0 && a.Scope != "*" {
		return reply, errDenied
	}
	if req.organize() {
		return g.organizeChat(device, a, req)
	}
	c, err := g.connected(a, req.Thread)
	if err != nil {
		return reply, err
	}
	defer c.ws.Close()
	if !g.claim("request:" + req.RequestID) {
		return reply, errChanged
	}
	if req.pluginChange() {
		return g.updatePlugin(c, device, a, req)
	}
	if req.skillChange() {
		return g.updateSkill(c, device, a, req)
	}
	if req.Kind == "fork" {
		return g.fork(c, device, a, req)
	}
	if req.Kind == "stopTerminal" {
		return g.stopTerminal(c, device, a, req)
	}
	if req.Kind == "goal" {
		return g.updateObjective(c, device, a, req)
	}
	if req.Kind == "review" {
		if req.Reply.async() {
			return g.answerAsync(c, device, a, req)
		}
		return g.answer(c, device, a, req)
	}
	if req.mcpChange() {
		return g.updateMCP(c, device, a, req)
	}
	if req.memoryChange() {
		return g.updateMemory(c, device, a, req)
	}
	if req.scheduleChange() {
		return g.updateSchedule(c, device, a, req)
	}
	if req.Kind == "schedule" {
		return g.propose(c, device, a, req)
	}
	var catalog []skill
	if len(req.Skills) > 0 {
		if catalog, err = c.skills(req.Thread); err != nil {
			return reply, err
		}
	}
	input, err := req.input(catalog)
	if err != nil {
		return reply, err
	}
	var mode wire
	if req.Kind == "create" || req.Kind == "standalone" {
		if err = c.checkModel(req, threadSettings{}); err != nil {
			return reply, err
		}
		args, err := c.newThreadArgs(req)
		if err != nil {
			return reply, err
		}
		if err = g.checkOwner(c, device, a); err != nil {
			return reply, err
		}
		var created struct{ Thread struct{ ID string } }
		if err = c.call("thread/start", args, &created); err != nil {
			return reply, err
		}
		if created.Thread.ID == "" {
			return reply, errChanged
		}
		req.Thread = created.Thread.ID
		if err = g.checkOwner(c, device, a); err != nil {
			g.invalidate()
			return reply, errors.New("thread created but first message not submitted")
		}
		g.rememberThread(req.Thread, a.Account)
	} else {
		if req.Mode != nil && !c.supportsModes() {
			return reply, errChanged
		}
		settings, e := c.resumeSettings(req.Thread)
		if e != nil {
			return reply, e
		}
		if err = c.checkModel(req, settings); err != nil {
			return reply, err
		}
		if req.Mode != nil {
			mode, err = req.modeParams(settings)
			if err != nil {
				return reply, err
			}
		}
		var latest struct{ Data []rawTurn }
		query := wire{"threadId": req.Thread, "itemsView": "notLoaded", "limit": 1, "sortDirection": "desc"}
		if req.Kind == "compact" {
			q, err := c.queue(req.Thread)
			if err != nil {
				return reply, err
			}
			if q.More || len(q.Items) != 0 {
				return reply, errChanged
			}
			query["itemsView"] = "full"
			query["deferImages"] = true
		}
		if err = g.checkOwner(c, device, a); err != nil {
			return reply, err
		}
		if err = c.call("thread/turns/list", query, &latest); err != nil {
			return reply, err
		}
		var current rawTurn
		if len(latest.Data) > 0 {
			current = latest.Data[0]
		}
		if err = req.check(current); err != nil {
			return reply, err
		}
	}
	if g.access(device) != a {
		return reply, errDenied
	}
	reply.Thread = req.Thread
	defer g.invalidate()
	if req.queueChange() {
		return g.changeQueue(c, device, a, req, input)
	}
	if req.Kind == "compact" {
		// The service returns an empty receipt. Completion is a separate turn event.
		return reply, c.call("thread/compact/start", wire{"threadId": req.Thread}, nil)
	}
	if req.Kind == "interrupt" {
		reply.Turn = req.Turn
		return reply, c.call("turn/interrupt", wire{"threadId": req.Thread, "turnId": req.Turn}, nil)
	}
	params := wire{"threadId": req.Thread, "clientUserMessageId": req.RequestID, "input": input}
	if req.Kind == "steer" {
		params["expectedTurnId"] = req.Turn
		var confirmation struct{ TurnID string }
		if err = c.call("turn/steer", params, &confirmation); err != nil {
			return reply, err
		}
		if confirmation.TurnID != req.Turn {
			return reply, errChanged
		}
		reply.Turn = confirmation.TurnID
		return reply, nil
	}
	if mode != nil {
		params["collaborationMode"] = mode
	} else if req.Model != "" {
		params["model"] = req.Model
	}
	if mode == nil && req.Effort != "" {
		params["effort"] = req.Effort
	}
	if req.Speed != nil {
		params["serviceTierForTurn"] = req.Speed.Tier
	}
	var started struct{ Turn struct{ ID string } }
	if err = c.call("turn/start", params, &started); err != nil {
		return reply, err
	}
	reply.Turn = started.Turn.ID
	if reply.Turn == "" {
		return reply, errors.New("missing turn receipt")
	}
	return reply, nil
}
func (g *gateway) conversations(w http.ResponseWriter, r *http.Request, device string) {
	a := g.access(device)
	// Older clients do not send a precondition. Validate all privileges
	// separately in either case. Never replay a stale draft as a new owner.
	if version := r.Header.Get("X-Modex-Grant"); version != "" && version != a.version() {
		fail(w, errChanged)
		return
	}
	if a.Scope == "" {
		fail(w, errDenied)
		return
	}
	if r.URL.Path == "/v1/action" {
		var act action
		decoder := json.NewDecoder(http.MaxBytesReader(w, r.Body, 7<<20))
		decoder.DisallowUnknownFields()
		if decoder.Decode(&act) != nil {
			fail(w, errInput)
			return
		}
		g.actions.Lock()
		defer g.actions.Unlock()
		if !g.routeAllowsReq(r, device) {
			fail(w, errDenied)
			return
		}
		result, err := g.mutate(device, a, act)
		if err != nil {
			fail(w, err)
			return
		}
		g.stamp(device, r)
		jsonOut(w, result)
		return
	}
	query := r.URL.Query()
	id := query.Get("thread")
	if (r.URL.Path == "/v1/workspace" && !a.permitsWorkspace(id, query.Get("kind"))) ||
		(r.URL.Path == "/v1/changes" && !a.Changes) || (r.URL.Path == "/v1/files" && !a.Files) {
		fail(w, errDenied)
		return
	}
	if r.URL.Path == "/v1/library" || r.URL.Path == "/v1/threads" {
		if a.Scope != "*" {
			fail(w, errDenied)
			return
		}
		kind := r.URL.Query().Get("kind")
		if r.URL.Path != "/v1/library" || (kind != "skills" && kind != "mcp" && kind != "terminals" && kind != "scheduling") {
			id = ""
		}
	} else if id == "" {
		fail(w, errInput)
		return
	}
	c, err := g.connected(a, id)
	if err != nil {
		fail(w, err)
		return
	}
	defer c.ws.Close()
	if g.access(device) != a || !g.routeAllowsReq(r, device) {
		fail(w, errDenied)
		return
	}
	g.stamp(device, r)
	if r.URL.Path == "/v1/events" {
		g.events(w, r, c, device, a, id)
		return
	}
	var value any
	if r.URL.Path == "/v1/library" {
		if kind := r.URL.Query().Get("kind"); kind == "usage" {
			value, err = c.usageHistory(a)
		} else if kind == "cockpit" {
			value, err = g.cockpitQuotas(r.Context(), c, a)
		} else if kind == "memory" {
			value, err = c.memoryRows(a)
		} else if kind == "terminals" {
			value, err = c.taskBoard(a, id)
		} else if kind == "plugins" || kind == "market" {
			value, err = c.pluginRows(a, kind == "market")
		} else if kind == "mcp" {
			value, _, err = c.mcpBoard(id, a)
		} else if r.URL.Query().Get("kind") == "skills" {
			value, err = c.skillList(id, a.SkillAdmin)
		} else if r.URL.Query().Get("kind") == "scheduling" {
			value, err = g.scheduleList(c, a, id)
		} else {
			value, err = c.library(r.URL.Query().Get("kind"))
		}
	} else if r.URL.Path == "/v1/outline" {
		value, err = c.outline(id, r.URL.Query().Get("cursor"))
	} else if r.URL.Path == "/v1/threads" {
		ov := g.overview()
		if ov.pid != c.pid || ov.account != a.Account {
			fail(w, errDenied)
			return
		}
		var page threadPage
		page, err = c.browse(query.Get("search"), query.Get("cursor"), query.Get("archived") == "1", ov.roots)
		page.Chats = visibleCards(page.Chats, a)
		value = page
	} else if r.URL.Path == "/v1/changes" {
		if query.Get("scope") == "conversation" {
			value, err = c.appliedChanges(id, query.Get("cursor"))
		} else if query.Has("review") {
			value, err = c.patchPreview(a, id, query.Get("turn"), query.Get("review"), query.Get("version"))
		} else {
			value, err = c.readChanges(id, query.Get("turn"), query.Get("item"))
		}
	} else if r.URL.Path == "/v1/workspace" {
		value, err = g.workspaceRead(r.Context(), c, id, query)
	} else if r.URL.Path == "/v1/files" {
		value, err = c.searchFiles(id, r.URL.Query().Get("q"))
	} else if r.URL.Path == "/v1/image" {
		value, err = c.readImage(id, r.URL.Query())
	} else if r.URL.Path == "/v1/queue" {
		value, err = c.queue(id)
	} else if r.URL.Path == "/v1/details" {
		value, err = c.details(id, a)
	} else {
		value, err = c.history(id, r.URL.Query().Get("cursor"))
	}
	if err != nil {
		fail(w, err)
		return
	}
	if err := g.checkOwner(c, device, a); err != nil {
		fail(w, err)
		return
	}
	// A paged traversal or local scan can span an account or thread change.
	if (r.URL.Path == "/v1/workspace" || r.URL.Path == "/v1/image" || r.URL.Path == "/v1/changes" || r.URL.Path == "/v1/outline") && g.checkThreadVisible(c, a, id) != nil {
		fail(w, errDenied)
		return
	}
	if g.access(device) != a || !g.routeAllowsReq(r, device) {
		fail(w, errDenied)
		return
	}
	jsonOut(w, value)
}

func canCompactAfter(t turn) bool {
	switch t.Status {
	case "completed", "interrupted", "failed":
	default:
		return false
	}
	if t.Status == "completed" {
		for _, it := range t.Items {
			if it.Role == "compaction" {
				return false
			}
		}
	}
	return true
}
