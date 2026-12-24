package main

import (
	"archive/zip"
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path"
)

// Read the same signed bytes that will be served. Do not extract the app,
// re-sign it, or serve other files in the build directory.
type appInfo struct {
	ID         string `json:"CFBundleIdentifier"`
	Name       string `json:"CFBundleDisplayName"`
	BundleName string `json:"CFBundleName"`
	Version    string `json:"CFBundleShortVersionString"`
	Build      string `json:"CFBundleVersion"`
}

func readPackage(file string) (appInfo, []byte, error) {
	var info appInfo
	f, err := os.Open(file)
	if err != nil {
		return info, nil, err
	}
	defer f.Close()
	const limit = 256 << 20
	data, err := io.ReadAll(io.LimitReader(f, limit+1))
	if err != nil {
		return info, nil, err
	}
	if len(data) > limit {
		return info, nil, errors.New("package exceeds 256 MiB")
	}
	z, err := zip.NewReader(bytes.NewReader(data), int64(len(data)))
	if err != nil {
		return info, nil, err
	}
	var plist *zip.File
	for _, entry := range z.File {
		if ok, _ := path.Match("Payload/*.app/Info.plist", entry.Name); !ok {
			continue
		}
		if plist != nil || entry.UncompressedSize64 > 1<<20 {
			return info, nil, errors.New("invalid or ambiguous app Info.plist")
		}
		plist = entry
	}
	if plist == nil {
		return info, nil, errors.New("missing app Info.plist")
	}
	rc, err := plist.Open()
	if err != nil {
		return info, nil, err
	}
	defer rc.Close()
	// iOS archives usually contain binary property lists. Use macOS's
	// built-in parser and only pass the embedded Info.plist to it.
	convert := exec.Command("/usr/bin/plutil", "-convert", "json", "-o", "-", "--", "-")
	convert.Stdin = io.LimitReader(rc, 1<<20+1)
	raw, err := convert.Output()
	if err != nil {
		return info, nil, fmt.Errorf("plutil: %w", err)
	}
	if err := json.Unmarshal(raw, &info); err != nil {
		return info, nil, err
	}
	if info.Name == "" {
		info.Name = info.BundleName
	}
	if info.Name == "" || info.ID == "" || info.Build == "" || info.Version == "" {
		return info, nil, errors.New("missing app name, bundle ID, version or build")
	}
	return info, data, nil
}
