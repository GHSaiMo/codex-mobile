package main

import (
	"os"
	"os/exec"
	"path/filepath"

	"golang.org/x/sys/windows/registry"
)

// A login companion can inherit an older PATH than the interactive terminal.
// Consult Git for Windows' installer when needed, including non-system drives.
// Neither the conversation's directory nor user-supplied filenames take part
// in discovery. Never look for a binary in a repository.
func gitForWindows() (string, error) {
	if exe, err := exec.LookPath("git.exe"); err == nil && localGitPath(exe) {
		return exe, nil
	}
	for _, hive := range []registry.Key{registry.LOCAL_MACHINE, registry.CURRENT_USER} {
		for _, view := range []uint32{registry.WOW64_64KEY, registry.WOW64_32KEY} {
			key, err := registry.OpenKey(hive, `SOFTWARE\GitForWindows`, registry.QUERY_VALUE|view)
			if err != nil {
				continue
			}
			path, _, err := key.GetStringValue("InstallPath")
			key.Close()
			if err == nil {
				if exe := installedGit(path); exe != "" {
					return exe, nil
				}
			}
		}
	}
	for _, root := range []string{
		filepath.Join(os.Getenv("ProgramFiles"), "Git"),
		filepath.Join(os.Getenv("LocalAppData"), "Programs", "Git"),
	} {
		if exe := installedGit(root); exe != "" {
			return exe, nil
		}
	}
	return "", errGitUnavailable
}

func localGitPath(path string) bool {
	return filepath.IsAbs(path) && len(filepath.VolumeName(path)) == 2
}

func installedGit(root string) string {
	if !localGitPath(root) || filepath.Clean(root) != root {
		return ""
	}
	exe := filepath.Join(root, "cmd", "git.exe")
	if st, err := os.Lstat(exe); err == nil && st.Mode().IsRegular() {
		return exe
	}
	return ""
}
