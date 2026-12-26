//go:build windows

package main

import (
	"syscall"
	"time"
	"unsafe"

	"codex-mobile/host/internal/winlaunch"
)

const (
	winDesktopReadObjects             = 0x0001
	winUOIName                        = 2
	winErrAccessDenied                = syscall.Errno(5)
	winProcessQueryLimitedInformation = 0x1000
)

var (
	user32DLL                    = syscall.NewLazyDLL("user32.dll")
	kernel32DLL                  = syscall.NewLazyDLL("kernel32.dll")
	procGetLastInput             = user32DLL.NewProc("GetLastInputInfo")
	procOpenInputDesktop         = user32DLL.NewProc("OpenInputDesktop")
	procCloseDesktop             = user32DLL.NewProc("CloseDesktop")
	procGetUserObjectInfoW       = user32DLL.NewProc("GetUserObjectInformationW")
	procGetForegroundWindow      = user32DLL.NewProc("GetForegroundWindow")
	procGetWindowThreadProcessId = user32DLL.NewProc("GetWindowThreadProcessId")
	procGetTickCount64           = kernel32DLL.NewProc("GetTickCount64")
	procOpenProcess              = kernel32DLL.NewProc("OpenProcess")
	procCloseHandle              = kernel32DLL.NewProc("CloseHandle")
	procQueryFullProcessImageW   = kernel32DLL.NewProc("QueryFullProcessImageNameW")
)

type winLastInputInfo struct {
	cbSize uint32
	dwTime uint32
}

func probeWindowsForegroundApp() (supported bool, appName string, isCodex bool) {
	if procGetForegroundWindow.Find() != nil ||
		procGetWindowThreadProcessId.Find() != nil ||
		procOpenProcess.Find() != nil ||
		procCloseHandle.Find() != nil ||
		procQueryFullProcessImageW.Find() != nil {
		return false, "", false
	}

	hwnd, _, _ := procGetForegroundWindow.Call()
	if hwnd == 0 {
		return true, "", false
	}
	var pid uint32
	_, _, _ = procGetWindowThreadProcessId.Call(hwnd, uintptr(unsafe.Pointer(&pid)))
	if pid == 0 {
		return false, "", false
	}

	hProc, _, _ := procOpenProcess.Call(winProcessQueryLimitedInformation, 0, uintptr(pid))
	if hProc == 0 {
		return false, "", false
	}
	defer procCloseHandle.Call(hProc)

	var pathBuf [512]uint16
	size := uint32(len(pathBuf))
	ok, _, _ := procQueryFullProcessImageW.Call(
		hProc,
		0,
		uintptr(unsafe.Pointer(&pathBuf[0])),
		uintptr(unsafe.Pointer(&size)),
	)
	if ok == 0 || size == 0 {
		return false, "", false
	}
	imagePath := syscall.UTF16ToString(pathBuf[:size])
	matched := winlaunch.Desktop(imagePath) || isWindowsCodexForeground(imagePath, configuredCustomDesktopAppPath())
	return true, baseFromPathAnyOS(imagePath), matched
}

func probeDesktopPresenceOS() desktopPresenceSnapshot {
	if procGetLastInput.Find() != nil || procGetTickCount64.Find() != nil {
		return desktopPresenceSnapshot{Supported: false, CheckedAt: time.Now()}
	}

	if procOpenInputDesktop.Find() == nil {
		hDesk, _, callErr := procOpenInputDesktop.Call(0, 0, winDesktopReadObjects)
		if hDesk == 0 {
			if callErr == winErrAccessDenied {
				return desktopPresenceSnapshot{
					Supported:           true,
					ScreenLocked:        true,
					ForegroundSupported: procGetForegroundWindow.Find() == nil,
					CheckedAt:           time.Now(),
				}
			}
			return desktopPresenceSnapshot{Supported: false, CheckedAt: time.Now()}
		}
		if procCloseDesktop.Find() == nil {
			defer procCloseDesktop.Call(hDesk)
		}
		if procGetUserObjectInfoW.Find() == nil {
			var nameBuf [128]uint16
			var needed uint32
			ok, _, _ := procGetUserObjectInfoW.Call(
				hDesk,
				winUOIName,
				uintptr(unsafe.Pointer(&nameBuf[0])),
				uintptr(len(nameBuf)*2),
				uintptr(unsafe.Pointer(&needed)),
			)
			if ok != 0 && parseWindowsDesktopNameLocked(syscall.UTF16ToString(nameBuf[:])) {
				return desktopPresenceSnapshot{
					Supported:           true,
					ScreenLocked:        true,
					ForegroundSupported: procGetForegroundWindow.Find() == nil,
					CheckedAt:           time.Now(),
				}
			}
		}
	}

	info := winLastInputInfo{cbSize: uint32(unsafe.Sizeof(winLastInputInfo{}))}
	ret, _, _ := procGetLastInput.Call(uintptr(unsafe.Pointer(&info)))
	if ret == 0 {
		return desktopPresenceSnapshot{Supported: false, CheckedAt: time.Now()}
	}
	tick64, _, _ := procGetTickCount64.Call()
	nowTick32 := uint32(tick64)
	idleMs := nowTick32 - info.dwTime

	fgSupported, fgApp, fgIsCodex := probeWindowsForegroundApp()

	return desktopPresenceSnapshot{
		Supported:           true,
		ScreenLocked:        false,
		IdleDuration:        time.Duration(idleMs) * time.Millisecond,
		ForegroundSupported: fgSupported,
		ForegroundApp:       fgApp,
		ForegroundIsCodex:   fgIsCodex,
		CheckedAt:           time.Now(),
	}
}
