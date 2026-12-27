package winlaunch

import (
	"net"
	"os"
	"path/filepath"
	"testing"

	"golang.org/x/sys/windows"
)

func TestContainerReadAccessDoesNotReachPrivateState(t *testing.T) {
	base := filepath.Join(t.TempDir(), "gateway")
	state := filepath.Join(base, "state")
	if err := CreateContainer(base); err != nil {
		t.Fatal(err)
	}
	if err := CreatePrivate(state, false); err != nil {
		t.Fatal(err)
	}
	key := filepath.Join(state, "test")
	if err := os.WriteFile(key, []byte("test"), 0600); err != nil {
		t.Fatal(err)
	}
	user, err := windows.GetCurrentProcessToken().GetTokenUser()
	if err != nil {
		t.Fatal(err)
	}
	setACL := func(rights string) {
		t.Helper()
		sd, e := windows.SecurityDescriptorFromString("D:P(A;OICI;FA;;;" + user.User.Sid.String() + ")(A;OICI;" + rights + ";;;BU)")
		if e != nil {
			t.Fatal(e)
		}
		dacl, _, e := sd.DACL()
		if e != nil {
			t.Fatal(e)
		}
		if e = windows.SetNamedSecurityInfo(base, windows.SE_FILE_OBJECT, windows.DACL_SECURITY_INFORMATION|windows.PROTECTED_DACL_SECURITY_INFORMATION, nil, nil, dacl, nil); e != nil {
			t.Fatal(e)
		}
	}
	setACL("FRFX")
	if Private(base, os.ModeDir) || !Container(base) || !Private(key, 0) {
		t.Fatal("container access leaked into the protected directory")
	}
	setACL("FW")
	if Container(base) || CreateContainer(base) == nil {
		t.Fatal("accepted a writable container")
	}
}

func TestPrivateDirectoryAndPeer(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "ipc")
	if err := CreatePrivate(dir, false); err != nil {
		t.Fatal(err)
	}
	if !Private(dir, os.ModeDir) || Private(dir, 0) {
		t.Fatal("wrong type")
	}
	if e := CreatePrivate(dir, false); e == nil {
		t.Fatal("directory reused")
	}
	l, err := net.Listen("unix", filepath.Join(dir, "rpc.sock"))
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	if !Private(l.Addr().String(), os.ModeSocket) {
		t.Fatal("socket type")
	}
	done := make(chan error, 1)
	go func() {
		c, e := l.Accept()
		if e == nil {
			defer c.Close()
			var b [1]byte
			_, e = c.Read(b[:])
		}
		done <- e
	}()
	c, e := net.Dial("unix", l.Addr().String())
	if e != nil {
		t.Fatal(e)
	}
	defer c.Close()
	pid, err := PeerPID(c)
	if err != nil || pid != os.Getpid() {
		t.Fatalf("peer PID unavailable: pid=%d err=%v", pid, err)
	}
	c.Write([]byte{1})
	if e = <-done; e != nil {
		t.Fatal(e)
	}
	if image, e := Image(pid); e != nil || Backend(image) || Desktop(image) {
		t.Fatalf("unexpected peer: %v", e)
	}
}
func TestPeerPIDUnsupportedClassification(t *testing.T) {
	if !isPeerPIDUnsupported(windows.WSAEOPNOTSUPP) {
		t.Fatal("expected WSAEOPNOTSUPP to be classified as unsupported")
	}
	if !isPeerPIDUnsupported(windows.ERROR_NOT_SUPPORTED) {
		t.Fatal("expected ERROR_NOT_SUPPORTED to be classified as unsupported")
	}
	for _, err := range []error{nil, os.ErrPermission, windows.WSAEINVAL, windows.ERROR_ACCESS_DENIED} {
		if isPeerPIDUnsupported(err) {
			t.Fatalf("unexpectedly classified %v as unsupported", err)
		}
	}
}

func TestTransientSnapshotErrorClassification(t *testing.T) {
	if !isTransientSnapshotErr(windows.ERROR_BAD_LENGTH) {
		t.Fatal("expected ERROR_BAD_LENGTH to be transient")
	}
	if !isTransientSnapshotErr(windows.ERROR_PARTIAL_COPY) {
		t.Fatal("expected ERROR_PARTIAL_COPY to be transient")
	}
	for _, err := range []error{nil, os.ErrPermission, windows.ERROR_ACCESS_DENIED, windows.ERROR_INVALID_PARAMETER} {
		if isTransientSnapshotErr(err) {
			t.Fatalf("unexpectedly classified %v as transient snapshot error", err)
		}
	}
}

func TestInstalledPackage(t *testing.T) {
	if os.Getenv("MODEX_WINDOWS_INTEGRATION") != "1" {
		t.Skip("requires installed Windows app")
	}
	img, e := Find()
	if e != nil {
		t.Fatal(e)
	}
	if !Desktop(img) || !Backend(CLI(img)) {
		t.Fatal("unexpected package name")
	}
}
