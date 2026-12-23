package maclaunch

import "testing"

func TestOfficialDesktopAncestry(t *testing.T) {
	helper := framework + "160.0/Helpers/Codex (Aperitif).app/Contents/MacOS/Codex (Aperitif)"
	for _, tc := range []struct {
		parent, owner string
		want          bool
	}{
		{GUI, "", true}, {helper, GUI, true}, {helper, "", false}, {helper, "/Applications/Other.app/Contents/MacOS/ChatGPT", false},
		{"/tmp/ChatGPT", GUI, false}, {"/bin/zsh", GUI, false}, {framework + "../../Helpers/X.app/Contents/MacOS/ChatGPT", GUI, false}, {CLI, GUI, false},
	} {
		got := fromDesktop(40, func(pid int) (int, string) {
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
			t.Errorf("parent %q owner %q got %t", tc.parent, tc.owner, got)
		}
	}
}
