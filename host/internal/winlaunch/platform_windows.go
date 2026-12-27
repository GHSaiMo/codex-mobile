// Package winlaunch handles the per-user Windows desktop and its local IPC.
package winlaunch

import (
	"context"
	"errors"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"syscall"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
)

// ErrPeerPIDUnsupported indicates the Windows AF_UNIX driver on this OS build
// does not implement SIO_AF_UNIX_GETPEERPID.
var ErrPeerPIDUnsupported = errors.New("AF_UNIX peer PID query unsupported on this Windows build")

func isPeerPIDUnsupported(err error) bool {
	return errors.Is(err, windows.WSAEOPNOTSUPP) || errors.Is(err, windows.ERROR_NOT_SUPPORTED)
}

func Private(path string, mode os.FileMode) bool {
	return checkACL(path, mode, false, false)
}

// The desktop sandbox can add read/traverse access to directories directly
// under the user profile. The outer container must never hold secrets. It
// may be traversed, but only its owner and administrators can modify it.
func Container(path string) bool {
	return checkACL(path, os.ModeDir, true, true)
}

func checkACL(path string, mode os.FileMode, container, protected bool) bool {
	info, err := os.Lstat(path)
	if err != nil || info.Mode().Type() != mode {
		return false
	}
	// AF_UNIX is a reparse point. Restrict the containing directory, then
	// check the connected socket's peer PID and signed package path separately.
	if mode == os.ModeSocket {
		return Private(filepath.Dir(path), os.ModeDir)
	}
	a, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return false
	}
	attrs, err := windows.GetFileAttributes(a)
	if err != nil || attrs&windows.FILE_ATTRIBUTE_REPARSE_POINT != 0 {
		return false
	}
	me, err := windows.GetCurrentProcessToken().GetTokenUser()
	if err != nil {
		return false
	}
	sd, err := windows.GetNamedSecurityInfo(path, windows.SE_FILE_OBJECT, windows.OWNER_SECURITY_INFORMATION|windows.DACL_SECURITY_INFORMATION)
	if err != nil {
		return false
	}
	if protected {
		control, _, e := sd.Control()
		if e != nil || control&windows.SE_DACL_PROTECTED == 0 {
			return false
		}
	}
	owner, _, err := sd.Owner()
	if err != nil || owner == nil || (!owner.Equals(me.User.Sid) && !owner.IsWellKnown(windows.WinBuiltinAdministratorsSid)) {
		return false
	}
	acl, _, err := sd.DACL()
	if err != nil || acl == nil {
		return false
	}
	user := false
	for i := uint32(0); i < uint32(acl.AceCount); i++ {
		var ace *windows.ACCESS_ALLOWED_ACE
		if windows.GetAce(acl, i, &ace) != nil || ace == nil {
			return false
		}
		if ace.Header.AceType == windows.ACCESS_DENIED_ACE_TYPE {
			continue
		}
		if ace.Header.AceType != windows.ACCESS_ALLOWED_ACE_TYPE {
			return false
		}
		sid := (*windows.SID)(unsafe.Pointer(&ace.SidStart))
		if sid.Equals(me.User.Sid) {
			user = true
			continue
		}
		if container && ace.Mask&^(windows.FILE_GENERIC_READ|windows.FILE_GENERIC_EXECUTE) == 0 {
			continue
		}
		if !sid.IsWellKnown(windows.WinLocalSystemSid) && !sid.IsWellKnown(windows.WinBuiltinAdministratorsSid) {
			return false
		}
	}
	return user
}

// Create with a protected DACL atomically. Never rewrite an existing ACL.
func CreatePrivate(path string, existing bool) error {
	return createDirectory(path, existing, false)
}

func CreateContainer(path string) error {
	return createDirectory(path, true, true)
}

func createDirectory(path string, existing, container bool) error {
	me, err := windows.GetCurrentProcessToken().GetTokenUser()
	if err != nil {
		return err
	}
	id := me.User.Sid.String()
	sd, err := windows.SecurityDescriptorFromString("O:" + id + "D:P(A;OICI;FA;;;" + id + ")")
	if err != nil {
		return err
	}
	p, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return err
	}
	var sa windows.SecurityAttributes
	sa.Length = uint32(unsafe.Sizeof(sa))
	sa.SecurityDescriptor = sd
	if err = windows.CreateDirectory(p, &sa); err != nil && !(existing && errors.Is(err, windows.ERROR_ALREADY_EXISTS)) {
		return err
	}
	if !checkACL(path, os.ModeDir, container, true) {
		return os.ErrPermission
	}
	return nil
}

func Image(pid int) (string, error) {
	if pid <= 1 {
		return "", os.ErrPermission
	}
	h, err := windows.OpenProcess(windows.PROCESS_QUERY_LIMITED_INFORMATION, false, uint32(pid))
	if err != nil {
		return "", err
	}
	defer windows.CloseHandle(h)
	var token windows.Token
	if err = windows.OpenProcessToken(h, windows.TOKEN_QUERY, &token); err != nil {
		return "", err
	}
	defer token.Close()
	user, err := token.GetTokenUser()
	if err != nil {
		return "", err
	}
	me, err := windows.GetCurrentProcessToken().GetTokenUser()
	if err != nil || !me.User.Sid.Equals(user.User.Sid) {
		return "", os.ErrPermission
	}
	buf := make([]uint16, 32768)
	n := uint32(len(buf))
	if err = windows.QueryFullProcessImageName(h, 0, &buf[0], &n); err != nil {
		return "", err
	}
	return windows.UTF16ToString(buf[:n]), nil
}

func PeerPID(conn net.Conn) (int, error) {
	sock, ok := conn.(syscall.Conn)
	if !ok {
		return 0, os.ErrPermission
	}
	rc, err := sock.SyscallConn()
	if err != nil {
		return 0, err
	}
	var pid, n uint32
	var inner error
	err = rc.Control(func(fd uintptr) {
		// Windows SDK afunix.h: SIO_AF_UNIX_GETPEERPID = _WSAIOR(IOC_VENDOR, 256).
		inner = windows.WSAIoctl(windows.Handle(fd), 0x58000100, nil, 0, (*byte)(unsafe.Pointer(&pid)), 4, &n, nil, 0)
	})
	if err != nil {
		return 0, err
	}
	if inner != nil {
		if isPeerPIDUnsupported(inner) {
			return 0, fmt.Errorf("%w: %w", ErrPeerPIDUnsupported, inner)
		}
		return 0, inner
	}
	// Winsock on Windows 10/11 can fill the PID while returning a zero byte count.
	// The initially zero PID must still match the authenticated process.
	if (n != 0 && n != 4) || pid < 2 {
		return 0, os.ErrPermission
	}
	return int(pid), nil
}

var packageName = regexp.MustCompile(`(?i)^OpenAI\.Codex_[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+_(x64|arm64)__2p2nqsd0c76g0$`)

func packageDir(dir string) bool {
	programs, err := windows.KnownFolderPath(windows.FOLDERID_ProgramFiles, 0)
	return err == nil && strings.EqualFold(filepath.Dir(dir), filepath.Join(programs, "WindowsApps")) && packageName.MatchString(filepath.Base(dir))
}
func Desktop(image string) bool {
	app := filepath.Dir(image)
	return strings.EqualFold(filepath.Base(image), "ChatGPT.exe") && strings.EqualFold(filepath.Base(app), "app") && packageDir(filepath.Dir(app))
}
func Backend(image string) bool {
	resources := filepath.Dir(image)
	return strings.EqualFold(filepath.Base(resources), "resources") && strings.EqualFold(filepath.Base(image), "codex.exe") && Desktop(filepath.Join(filepath.Dir(resources), "ChatGPT.exe"))
}
func Adapter(dir string) string { return filepath.Join(dir, "bin", "cm-desktop.exe") }

func Find() (string, error) {
	sys, err := windows.GetSystemDirectory()
	if err != nil {
		return "", err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, filepath.Join(sys, "WindowsPowerShell", "v1.0", "powershell.exe"), "-NoLogo", "-NoProfile", "-NonInteractive", "-Command",
		`[Console]::OutputEncoding=[Text.Encoding]::UTF8; (Get-AppxPackage -Name OpenAI.Codex | Where-Object PackageFamilyName -eq 'OpenAI.Codex_2p2nqsd0c76g0').InstallLocation`)
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
	out, err := cmd.Output()
	base := strings.TrimSpace(string(out))
	if err != nil || !packageDir(base) {
		return "", errors.New("未找到受支持的 OpenAI.Codex Windows 安装包")
	}
	image := filepath.Join(base, "app", "ChatGPT.exe")
	for _, file := range []string{image, CLI(image)} {
		st, err := os.Stat(file)
		if err != nil || !st.Mode().IsRegular() {
			return "", os.ErrNotExist
		}
	}
	return image, nil
}
func CLI(gui string) string { return filepath.Join(filepath.Dir(gui), "resources", "codex.exe") }

func isTransientSnapshotErr(err error) bool {
	return errors.Is(err, windows.ERROR_BAD_LENGTH) || errors.Is(err, windows.ERROR_PARTIAL_COPY)
}

func snapshotParentsOnce() (map[int]int, error) {
	h, err := windows.CreateToolhelp32Snapshot(windows.TH32CS_SNAPPROCESS, 0)
	if err != nil {
		return nil, err
	}
	defer windows.CloseHandle(h)
	var entry windows.ProcessEntry32
	entry.Size = uint32(unsafe.Sizeof(entry))
	parents := map[int]int{}
	for err = windows.Process32First(h, &entry); err == nil; err = windows.Process32Next(h, &entry) {
		parents[int(entry.ProcessID)] = int(entry.ParentProcessID)
	}
	if !errors.Is(err, windows.ERROR_NO_MORE_FILES) {
		return nil, err
	}
	return parents, nil
}

func Parents() (map[int]int, error) {
	var lastErr error
	for attempt := 0; attempt < 3; attempt++ {
		parents, err := snapshotParentsOnce()
		if err == nil {
			return parents, nil
		}
		lastErr = err
		if !isTransientSnapshotErr(err) || attempt == 2 {
			return nil, err
		}
		time.Sleep(time.Duration(attempt+1) * 15 * time.Millisecond)
	}
	return nil, lastErr
}

func HasDesktop() (bool, error) {
	h, err := windows.CreateToolhelp32Snapshot(windows.TH32CS_SNAPPROCESS, 0)
	if err != nil {
		return false, err
	}
	defer windows.CloseHandle(h)
	var entry windows.ProcessEntry32
	entry.Size = uint32(unsafe.Sizeof(entry))
	for err = windows.Process32First(h, &entry); err == nil; err = windows.Process32Next(h, &entry) {
		if strings.EqualFold(windows.UTF16ToString(entry.ExeFile[:]), "ChatGPT.exe") {
			if image, e := Image(int(entry.ProcessID)); e == nil && Desktop(image) {
				return true, nil
			}
		}
	}
	if errors.Is(err, windows.ERROR_NO_MORE_FILES) {
		return false, nil
	}
	return false, err
}
