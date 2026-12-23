package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"syscall"
	"time"

	"codex-mobile/host/internal/maclaunch"
)

// Only the local control panel and the installed per-user LaunchAgent can
// change the default. No device endpoint accepts these commands.
const cliVariable = "CODEX_CLI_PATH"

type launchControl func(...string) (string, error)
type launchReport struct {
	Enabled bool
	Active  bool
	Ready   bool
	Message string
}

func macControl(args ...string) (string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, "/bin/launchctl", args...).Output()
	return strings.TrimSuffix(string(out), "\n"), err
}

func (g *gateway) launchProfile(action string) launchReport {
	if runtime.GOOS != "darwin" {
		return launchReport{Message: "仅支持 macOS 图形登录会话"}
	}
	return applyProfile(g.dir, action, macControl)
}

func applyProfile(dir, action string, control launchControl) launchReport {
	var result launchReport
	describe := func(s string) launchReport { result.Message = s; return result }
	if !private(dir, os.ModeDir) {
		return describe("网关目录权限不正确")
	}
	// Serialize preference and login environment changes across the panel,
	// installer and the agent reapplying the preference at login.
	lock, err := os.OpenFile(filepath.Join(dir, "shared-launch.lock"), os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return describe("无法读取共享启动配置")
	}
	defer lock.Close()
	if syscall.Flock(int(lock.Fd()), syscall.LOCK_EX) != nil {
		return describe("无法锁定共享启动配置")
	}
	defer syscall.Flock(int(lock.Fd()), syscall.LOCK_UN)
	pref := filepath.Join(dir, maclaunch.Preference)
	b, err := os.ReadFile(pref)
	if (err != nil && !errors.Is(err, os.ErrNotExist)) || (err == nil && string(b) != maclaunch.Enabled && string(b) != maclaunch.Disabled) {
		return describe("无法识别共享启动配置，已保留原设置")
	}
	result.Enabled = string(b) == maclaunch.Enabled
	adapter := maclaunch.Adapter(dir)
	if action == "disable" {
		if save(pref, []byte(maclaunch.Disabled)) != nil {
			return describe("无法保存共享启动设置")
		}
		result.Enabled = false
	}
	manager, err := control("managername")
	if err != nil || manager != "Aqua" {
		return describe("请在当前用户的 macOS 图形登录会话内配置")
	}
	uid, err := control("manageruid")
	if err != nil || uid != strconv.Itoa(os.Getuid()) {
		return describe("无法确认当前图形登录用户")
	}
	current, err := control("getenv", cliVariable)
	if err != nil {
		return describe("无法读取当前登录环境")
	}
	if !result.Enabled && action != "enable" {
		if current == adapter {
			if action != "disable" && (action != "restore" || string(b) != maclaunch.Disabled) {
				return describe("偏好已停用，但登录环境仍指向适配器。请再次关闭默认共享。")
			}
			if _, err = control("unsetenv", cliVariable); err != nil {
				return describe("共享已停用，但清理登录环境失败")
			}
			if value, e := control("getenv", cliVariable); e != nil || value == adapter {
				return describe("共享已停用，登录环境尚未清理")
			}
		}
		result.Ready = true
		return describe("默认共享启动已关闭。下次普通启动使用原有桌面配置。")
	}
	if current != "" && current != adapter {
		return describe("检测到自定义 CODEX_CLI_PATH，已保留原值。可使用单次启动。")
	}
	url, err := control("getenv", "CODEX_APP_SERVER_WS_URL")
	if err != nil {
		return describe("无法确认桌面连接设置")
	}
	if url != "" {
		return describe("检测到自定义 CODEX_APP_SERVER_WS_URL，已保留原设置。")
	}
	if st, e := os.Lstat(adapter); e != nil || !st.Mode().IsRegular() || st.Mode().Perm()&0100 == 0 || st.Mode().Perm()&0022 != 0 || !private(filepath.Dir(adapter), os.ModeDir) || !private(filepath.Join(dir, "run"), os.ModeDir) {
		return describe("请重新安装网关并检查适配器和运行目录权限")
	}
	if !maclaunch.SocketFits(dir) {
		return describe("用户目录路径过长，无法建立共享套接字")
	}
	if action == "enable" && !result.Enabled {
		if save(pref, []byte(maclaunch.Enabled)) != nil {
			return describe("无法保存共享启动设置")
		}
		result.Enabled = true
	}
	if current != adapter {
		if action != "enable" && action != "restore" {
			return describe("默认共享启动尚未应用，请点「重新应用」")
		}
		if _, err = control("setenv", cliVariable, adapter); err != nil {
			return describe("无法设置当前用户的登录环境")
		}
		if value, e := control("getenv", cliVariable); e != nil || value != adapter {
			return describe("未能确认登录环境，仍可使用单次启动")
		}
	}
	result.Ready = true
	result.Active = true
	return describe("默认共享启动已就绪。完全退出后，可从 Dock 或 Spotlight 直接打开 Codex。")
}

func (g *gateway) launchCommand(action string) error {
	switch action {
	case "enable", "disable", "status":
		report := g.launchProfile(action)
		fmt.Println(report.Message)
		if report.Ready {
			return nil
		}
		return errors.New("shared launch is not ready")
	default:
		return errors.New("usage: cmgateway shared-launch enable|disable|status")
	}
}
