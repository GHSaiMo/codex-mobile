package main

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
	"unsafe"

	"codex-mobile/host/internal/winlaunch"
	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
)

const cliVariable = "CODEX_CLI_PATH"
const userEnvironment = "Environment"
const machineEnvironment = "SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Environment"

func lookupValue(root registry.Key, path, name string) (string, bool, error) {
	key, e := registry.OpenKey(root, path, registry.QUERY_VALUE)
	if errors.Is(e, registry.ErrNotExist) {
		return "", false, nil
	}
	if e != nil {
		return "", false, e
	}
	defer key.Close()
	val, typ, e := key.GetStringValue(name)
	if errors.Is(e, registry.ErrNotExist) {
		return "", false, nil
	}
	if e != nil || (typ != registry.SZ && typ != registry.EXPAND_SZ) {
		return "", false, os.ErrInvalid
	}
	return val, true, nil
}

// Notify Explorer in this interactive session. An already running terminal
// can still have the old environment until that terminal is reopened.
func notifyEnvironment() bool {
	var sid uint32
	if windows.ProcessIdToSessionId(uint32(os.Getpid()), &sid) != nil || sid == 0 {
		return false
	}
	p, _ := windows.UTF16PtrFromString(userEnvironment)
	fn := windows.NewLazySystemDLL("user32.dll").NewProc("SendMessageTimeoutW")
	const broadcast = 0xffff
	const settingChange = 0x1a
	const abortIfHung = 2
	r, _, _ := fn.Call(broadcast, settingChange, 0, uintptr(unsafe.Pointer(p)), abortIfHung, 1000, 0)
	return r != 0
}

type windowsEnvironment struct {
	user, machine         registry.Key
	userPath, machinePath string
	notify                func() bool
}

func (g *gateway) launchProfile(action string) launchReport {
	report := g.windowsProfile(action, windowsEnvironment{
		user: registry.CURRENT_USER, machine: registry.LOCAL_MACHINE,
		userPath: userEnvironment, machinePath: machineEnvironment, notify: notifyEnvironment,
	})
	if action == "status" {
		on, err := winlaunch.LoginEnabled(g.dir)
		switch {
		case err != nil:
			report.LoginMessage = "无法确认登录启动项，请检查是否有同名配置。"
		case on:
			report.LoginMessage = "已注册 Windows 登录启动项。"
		default:
			report.LoginMessage = "未注册 Windows 登录启动项。"
		}
		parent, e := winlaunch.Image(os.Getppid())
		if e == nil && strings.EqualFold(parent, winlaunch.Agent(g.dir)) {
			report.LoginMessage += "当前网关由常驻程序管理。"
		}
	}
	return report
}

func (g *gateway) windowsProfile(action string, env windowsEnvironment) launchReport {
	dir := g.dir
	report := launchReport{}
	finish := func(s string) launchReport { report.Message = s; return report }
	lock, err := winlaunch.Lock(dir, "shared-launch.lock")
	if err != nil {
		return finish("无法锁定 Windows 共享设置，请稍后重试。")
	}
	defer lock.Close()
	pref := winlaunch.PreferencePath(dir)
	data, err := os.ReadFile(pref)
	absent := os.IsNotExist(err)
	if !absent && (err != nil || !private(pref, 0) || (string(data) != winlaunch.Enabled && string(data) != winlaunch.Disabled)) {
		return finish("共享设置文件不可用，已保留原设置。")
	}
	report.Enabled = string(data) == winlaunch.Enabled
	adapter := winlaunch.Adapter(dir)
	current, exists, err := lookupValue(env.user, env.userPath, cliVariable)
	if err != nil {
		return finish("无法读取当前用户的启动设置。")
	}
	ours := strings.EqualFold(current, adapter)
	if action == "disable" {
		if err = save(pref, []byte(winlaunch.Disabled)); err != nil {
			return finish("无法保存停用设置。")
		}
		report.Enabled = false
		if ours && !absent {
			key, e := registry.OpenKey(env.user, env.userPath, registry.QUERY_VALUE|registry.SET_VALUE)
			if e != nil {
				return finish("请重新尝试清理用户环境变量。")
			}
			defer key.Close()
			val, _, e := key.GetStringValue(cliVariable)
			if e != nil || !strings.EqualFold(val, adapter) || key.DeleteValue(cliVariable) != nil {
				return finish("用户环境变量已变化，请检查后重试。")
			}
			env.notify()
		}
	}
	if !report.Enabled && action != "enable" {
		report.Ready = true
		return finish("默认共享启动已关闭，仍可单次启动。")
	}
	if exists && !ours {
		return finish("已保留自定义 CODEX_CLI_PATH。可使用单次启动。")
	}
	for _, name := range []string{cliVariable, "CODEX_APP_SERVER_WS_URL", "CODEX_APP_RUNTIME_CLI_PATH", "CODEX_APP_SERVER_USE_LOCAL_DAEMON"} {
		if _, ok, e := lookupValue(env.machine, env.machinePath, name); ok || e != nil {
			return finish("已保留系统的 " + name + " 配置，请使用单次启动。")
		}
		if name != cliVariable {
			if _, ok, e := lookupValue(env.user, env.userPath, name); ok || e != nil {
				return finish("已保留用户的 " + name + " 配置，请使用单次启动。")
			}
		}
	}
	if !winlaunch.Container(dir) || !private(filepath.Dir(adapter), os.ModeDir) || !private(adapter, 0) || !private(filepath.Join(dir, "run"), os.ModeDir) || !winlaunch.SocketFits(dir) {
		return finish("请检查适配器、目录权限和套接字路径长度。")
	}
	if action == "enable" && !report.Enabled {
		if err = save(pref, []byte(winlaunch.Enabled)); err != nil {
			return finish("无法保存共享设置。")
		}
		report.Enabled = true
	}
	if !ours {
		if action != "enable" && action != "restore" {
			return finish("默认共享尚未应用，请点「重新应用」。")
		}
		key, _, e := registry.CreateKey(env.user, env.userPath, registry.QUERY_VALUE|registry.SET_VALUE)
		if e != nil {
			return finish("无法打开当前用户的启动设置。")
		}
		defer key.Close()
		if _, _, e = key.GetStringValue(cliVariable); !errors.Is(e, registry.ErrNotExist) || key.SetStringValue(cliVariable, adapter) != nil {
			return finish("启动设置已变化，请检查并重试。")
		}
		if v, _, e := key.GetStringValue(cliVariable); e != nil || !strings.EqualFold(v, adapter) {
			return finish("无法确认已保存的启动设置。")
		}
	}
	report.Active, report.Ready = true, true
	if action == "enable" || !ours {
		if !env.notify() {
			return finish("已保存默认共享。若启动入口仍使用旧设置，请重新登录 Windows。")
		}
		return finish("已为当前 Windows 用户开启默认共享。请在工作完成后完全退出 Codex 再打开。")
	}
	return finish("当前 Windows 用户已开启默认共享。新的桌面进程将自动应用。")
}
