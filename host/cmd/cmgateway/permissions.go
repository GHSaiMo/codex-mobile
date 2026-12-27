package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
)

// Only these built-in pairs may leave the gateway. Never accept a profile ID,
// sandbox policy, workspace root or reviewer from a phone.
type permissionPreset struct{ mode, profile, policy string }

var permissionPresets = []permissionPreset{
	{"readOnly", ":read-only", "on-request"},
	{"workspace", ":workspace", "on-request"},
	{"full", ":danger-full-access", "never"},
}

type permissionSettings struct {
	Cwd                                     string
	ActivePermissionProfile, ApprovalPolicy json.RawMessage
	Sandbox, SandboxPolicy                  json.RawMessage
	RuntimeWorkspaceRoots                   []string
	ApprovalsReviewer                       string
}

func (s permissionSettings) currentPermission() string {
	var profile struct{ ID, Extends string }
	var policy string
	if json.Unmarshal(s.ActivePermissionProfile, &profile) != nil {
		return ""
	}
	if profile.Extends != "" || (profile.ID == "" && specified(s.ActivePermissionProfile)) {
		return "custom"
	}
	// A resume returns sandbox, while settings events use sandboxPolicy.
	// Do not present a built-in label if the effective policy contradicts it.
	raw := s.Sandbox
	if len(raw) == 0 {
		raw = s.SandboxPolicy
	}
	if len(raw) != 0 {
		var legacy struct {
			Type                                 string
			NetworkAccess                        bool
			WritableRoots                        []string
			ExcludeSlashTmp, ExcludeTmpdirEnvVar bool
		}
		if json.Unmarshal(raw, &legacy) != nil {
			return "custom"
		}
		var effective string
		switch {
		case legacy.Type == "dangerFullAccess":
			effective = ":danger-full-access"
		case legacy.Type == "readOnly" && !legacy.NetworkAccess && len(legacy.WritableRoots) == 0:
			effective = ":read-only"
		case legacy.Type == "workspaceWrite" && !legacy.NetworkAccess && !legacy.ExcludeSlashTmp &&
			!legacy.ExcludeTmpdirEnvVar && (profile.ID == ":workspace" || len(legacy.WritableRoots) == 0):
			effective = ":workspace"
		default:
			return "custom"
		}
		if profile.ID != "" && profile.ID != effective {
			return "custom"
		}
		profile.ID = effective
	}
	if profile.ID == "" {
		return ""
	}
	if json.Unmarshal(s.ApprovalPolicy, &policy) == nil {
		for _, p := range permissionPresets {
			if profile.ID == p.profile && policy == p.policy {
				return p.mode
			}
		}
	}
	return "custom"
}

type permissionChange struct {
	Mode    string `json:"mode"`
	Version string `json:"version"`
}

// Only the digest crosses the device boundary. Keep the resolved directory
// fixed through the last owner check and the creation receipt.
type permissionTarget struct{ path, resolved string }

func resolvePermissionTarget(path string) (permissionTarget, error) {
	if !filepath.IsAbs(path) {
		return permissionTarget{}, errChanged
	}
	resolved, err := filepath.EvalSymlinks(path)
	if err != nil {
		return permissionTarget{}, errChanged
	}
	info, err := os.Stat(resolved)
	if err != nil || !info.IsDir() {
		return permissionTarget{}, errChanged
	}
	return permissionTarget{path, resolved}, nil
}

func (t permissionTarget) matches(path string) bool {
	current, err := resolvePermissionTarget(path)
	return err == nil && sameHostPath(current.resolved, t.resolved)
}

type permissionWorkspace struct {
	target permissionTarget
	roots  []permissionTarget
}

// A new conversation previews only its working directory. The desktop
// may report it through an alias, but must not add an unpreviewed root.
func (w *permissionWorkspace) bindCreatedRoots(paths []string) bool {
	for _, path := range paths {
		if !w.target.matches(path) {
			return false
		}
		w.roots = append(w.roots, permissionTarget{path, w.target.resolved})
	}
	return true
}

func (w permissionWorkspace) unchanged() bool {
	for _, root := range w.roots {
		if !root.matches(root.path) {
			return false
		}
	}
	return w.target.matches(w.target.path)
}

type checkedPermission struct {
	permissionPreset
	permissionWorkspace
}

type permissionOptions struct {
	permissionWorkspace
	Choices []string `json:"choices"`
	Current string   `json:"current,omitempty"`
	Version string   `json:"version"`
}

func (a action) validatePermission() error {
	if a.Permission == nil {
		return nil
	}
	if len(a.Permission.Version) != 64 || (a.Kind != "start" && a.Kind != "standalone" && a.Kind != "create") ||
		(a.Kind == "start" && a.Project != "") {
		return errInput
	}
	for _, p := range permissionPresets {
		if a.Permission.Mode == p.mode {
			return nil
		}
	}
	return errInput
}

// Ask the desktop about the effective project policy. Custom profiles and
// their descriptions never cross the device boundary. A partial or ambiguous
// catalog must not certify a change.
func permissionChoices(call func(string, any, any) error, cwd string, full bool) ([]string, error) {
	var rules struct{ Requirements json.RawMessage }
	if err := call("configRequirements/read", nil, &rules); err != nil {
		return nil, err
	}
	var policy struct{ AllowedApprovalPolicies []json.RawMessage }
	if json.Unmarshal(rules.Requirements, &policy) != nil {
		return nil, errChanged
	}
	allowed := map[string]bool{}
	for _, raw := range policy.AllowedApprovalPolicies {
		var name string
		if json.Unmarshal(raw, &name) == nil {
			allowed[name] = true
		}
	}
	params := wire{"limit": 100}
	if cwd != "" {
		params["cwd"] = cwd
	}
	profiles := map[string]bool{}
	seen := map[string]bool{}
	for range 8 {
		var page struct {
			Data []struct {
				ID      string
				Allowed bool
			}
			NextCursor string
		}
		if err := call("permissionProfile/list", params, &page); err != nil {
			return nil, err
		}
		if page.Data == nil || len(page.Data) > 100 {
			return nil, errChanged
		}
		for _, row := range page.Data {
			if _, duplicate := profiles[row.ID]; duplicate || row.ID == "" {
				return nil, errChanged
			}
			profiles[row.ID] = row.Allowed
		}
		if page.NextCursor == "" {
			choices := []string{}
			for _, p := range permissionPresets {
				if !profiles[p.profile] || (p.mode == "full" && !full) {
					continue
				}
				if policy.AllowedApprovalPolicies != nil && !allowed[p.policy] {
					continue
				}
				choices = append(choices, p.mode)
			}
			return choices, nil
		}
		if seen[page.NextCursor] || len(page.NextCursor) > 4096 {
			return nil, errChanged
		}
		seen[page.NextCursor] = true
		params["cursor"] = page.NextCursor
	}
	return nil, errChanged
}

// Bind the preview to the server, account, pairing, destination and current
// settings. A standalone draft has no directory yet. Recheck its actual
// directory on submission without creating a directory just to open the menu.
func (c *rpc) permissionOptions(a access, thread, project string, s permissionSettings) (permissionOptions, error) {
	var out permissionOptions
	if a.Scope != "*" || !a.PermissionModes {
		return out, errDenied
	}
	if (thread != "" && (project != "" || len(s.ActivePermissionProfile) == 0 || len(s.ApprovalPolicy) == 0)) ||
		((thread != "" || project != "") && !filepath.IsAbs(s.Cwd)) {
		return out, errChanged
	}
	if s.Cwd != "" {
		target, err := resolvePermissionTarget(s.Cwd)
		if err != nil {
			return out, err
		}
		out.target = target
	}
	// The desktop preserves the spelling of runtime roots across resumes.
	// Bind their destinations too, including when the current mode is read-only.
	var resolvedRoots []string
	for _, path := range s.RuntimeWorkspaceRoots {
		root, err := resolvePermissionTarget(path)
		if err != nil {
			return out, err
		}
		out.roots = append(out.roots, root)
		resolvedRoots = append(resolvedRoots, root.resolved)
	}
	choices, err := permissionChoices(c.call, out.target.resolved, a.FullAccess)
	if err != nil {
		return out, err
	}
	resolved := out.target.resolved
	if thread == "" && project == "" {
		resolved = ""
		s.Cwd = ""
	}
	out.Choices = choices
	out.Current = s.currentPermission()
	data, err := json.Marshal([]any{c.pid, a.Account, a.version(), thread, project, s, resolved, resolvedRoots, choices})
	if err != nil {
		return out, errChanged
	}
	out.Version = digest(data)
	return out, nil
}

func (c *rpc) previewPermissions(a access, thread, project string) (permissionOptions, error) {
	if !a.PermissionModes || a.Scope != "*" {
		return permissionOptions{}, errDenied
	}
	if len(thread) > 150 || len(project) > 150 || (thread != "" && project != "") {
		return permissionOptions{}, errInput
	}
	var s permissionSettings
	if thread != "" {
		settings, err := c.resumeSettings(thread)
		if err != nil {
			return permissionOptions{}, err
		}
		s = settings.permissionSettings
	} else if project != "" {
		args, err := c.newThreadArgs(action{Kind: "create", Project: project})
		if err != nil {
			return permissionOptions{}, err
		}
		s.Cwd = args["cwd"].(string)
	}
	return c.permissionOptions(a, thread, project, s)
}

func (c *rpc) checkPermission(a access, req action, s permissionSettings) (checkedPermission, error) {
	options, err := c.permissionOptions(a, req.Thread, req.Project, s)
	if err != nil {
		return checkedPermission{}, err
	}
	if options.Version != req.Permission.Version || options.Current == req.Permission.Mode {
		return checkedPermission{}, errChanged
	}
	for _, p := range permissionPresets {
		if p.mode == req.Permission.Mode && slices.Contains(options.Choices, p.mode) {
			return checkedPermission{p, options.permissionWorkspace}, nil
		}
	}
	return checkedPermission{}, errDenied
}
