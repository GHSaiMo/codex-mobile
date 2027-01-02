package maclaunch

import "testing"

func TestOfficialDesktopAncestry(t *testing.T) {
	helper := framework + "160.0/Helpers/Codex (Aperitif).app/Contents/MacOS/Codex (Aperitif)"
	for _, tc := range []struct {
		parent, owner string
		want          int
	}{
		{GUI, "", 40}, {helper, GUI, 30}, {helper, "", 0}, {helper, "/Applications/Other.app/Contents/MacOS/ChatGPT", 0},
		{"/tmp/ChatGPT", GUI, 0}, {"/bin/zsh", GUI, 0}, {framework + "../../Helpers/X.app/Contents/MacOS/ChatGPT", GUI, 0}, {CLI, GUI, 0},
	} {
		got := desktopPID(40, func(pid int) (int, string) {
			if pid == 40 {
				return 30, tc.parent
			}
			if pid == 30 {
				return 1, tc.owner
			}
			t.Fatal("unexpected process")
			return 0, ""
		})
		if got != tc.want {
			t.Errorf("parent %q owner %q got %d", tc.parent, tc.owner, got)
		}
	}
}
