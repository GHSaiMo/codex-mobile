package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"time"
)

// Use the bundled executable at a known installation location. Do not search
// the project, PATH, a shell or the account store. Cockpit owns its local
// authentication; live quota refreshes and account switches are strictly
// opt-in and rate-/grant-gated by the gateway.
func cockpitExecutable() string {
	var candidates []string
	switch runtime.GOOS {
	case "darwin":
		const rel = "Applications/Cockpit Tools.app/Contents/MacOS/cockpit-cli-bundled"
		candidates = append(candidates, "/"+rel)
		if home, err := os.UserHomeDir(); err == nil {
			candidates = append(candidates, filepath.Join(home, rel))
		}
	case "windows":
		for _, base := range []string{os.Getenv("LOCALAPPDATA"), os.Getenv("ProgramFiles"), os.Getenv("ProgramFiles(x86)")} {
			if !filepath.IsAbs(base) || strings.HasPrefix(base, `\\`) {
				continue
			}
			for _, folder := range []string{"Cockpit Tools", filepath.Join("Programs", "Cockpit Tools")} {
				candidates = append(candidates, filepath.Join(base, folder, "cockpit-cli-bundled.exe"))
			}
		}
	}
	for _, name := range candidates {
		if !filepath.IsAbs(name) {
			continue
		}
		fi, e := os.Lstat(name)
		if e == nil && fi.Mode().IsRegular() && (windowsHost || fi.Mode()&0111 != 0 && fi.Mode()&0002 == 0) {
			return name
		}
	}
	return ""
}

var errCockpitUnavailable = errors.New("cockpit tools unavailable")

// Do not embed bytes.Buffer as the command's output directly: os/exec may
// choose ReadFrom and bypass an otherwise bounded Write method.
type boundedCockpitOutput struct{ data bytes.Buffer }

func (b *boundedCockpitOutput) Write(p []byte) (int, error) {
	if b.data.Len()+len(p) > 1<<20 {
		return 0, errCockpitUnavailable
	}
	return b.data.Write(p)
}

type cockpitCLI string

// The CLI needs the user's local settings and IPC directories. Don't pass
// through the gateway's credential, shell startup or injection variables.
func cockpitEnvironment() []string {
	var env []string
	for _, key := range []string{"HOME", "USER", "LANG", "TMPDIR", "TMP", "TEMP",
		"USERPROFILE", "LOCALAPPDATA", "APPDATA", "PROGRAMDATA", "SystemRoot", "WINDIR",
		"HOMEDRIVE", "HOMEPATH", "USERNAME"} {
		if value, ok := os.LookupEnv(key); ok {
			env = append(env, key+"="+value)
		}
	}
	if env == nil {
		return []string{}
	}
	return env
}

func (bin cockpitCLI) query(ctx context.Context, output any, args ...string) error {
	return bin.queryWithTimeout(ctx, 2500*time.Millisecond, output, args...)
}

func (bin cockpitCLI) queryWithTimeout(ctx context.Context, timeout time.Duration, output any, args ...string) error {
	if bin == "" || ctx.Err() != nil {
		return errCockpitUnavailable
	}
	ctx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, string(bin), append([]string{"--json", "account"}, args...)...)
	cmd.Dir = filepath.Dir(string(bin))
	cmd.Env = cockpitEnvironment()
	configureCockpitCommand(cmd)
	cmd.WaitDelay = 250 * time.Millisecond
	var out boundedCockpitOutput
	cmd.Stdout = &out
	if cmd.Run() != nil {
		return errCockpitUnavailable
	}
	if output != nil && json.Unmarshal(out.data.Bytes(), output) != nil {
		return errCockpitUnavailable
	}
	return nil
}
func (bin cockpitCLI) accounts(ctx context.Context) ([]cockpitAccount, error) {
	var accounts []cockpitAccount
	err := bin.query(ctx, &accounts, "list", "codex")
	return accounts, err
}
func (bin cockpitCLI) quota(ctx context.Context, id string) (cockpitQuota, error) {
	var envelope struct {
		AccountID, Platform string
		Quota               cockpitQuota
	}
	if !validCockpitID(id) || bin.query(ctx, &envelope, "quota", "codex", id) != nil ||
		envelope.AccountID != id || envelope.Platform != "codex" {
		return cockpitQuota{}, errCockpitUnavailable
	}
	return envelope.Quota, nil
}
func (bin cockpitCLI) quotaRefresh(ctx context.Context, id string) (cockpitQuota, error) {
	var envelope struct {
		AccountID, Platform string
		Quota               cockpitQuota
	}
	if !validCockpitID(id) || bin.queryWithTimeout(ctx, 8*time.Second, &envelope, "quota", "codex", id, "--refresh") != nil ||
		envelope.AccountID != id || envelope.Platform != "codex" {
		return cockpitQuota{}, errCockpitUnavailable
	}
	return envelope.Quota, nil
}
func (bin cockpitCLI) switchAccount(ctx context.Context, id string) error {
	if !validCockpitID(id) {
		return errCockpitUnavailable
	}
	var raw json.RawMessage
	return bin.queryWithTimeout(ctx, 20*time.Second, &raw, "switch", "codex", id, "--launch")
}
