//go:build !darwin && !windows

package main

import "time"

func probeDesktopPresenceOS() desktopPresenceSnapshot {
	return desktopPresenceSnapshot{
		Supported: false,
		CheckedAt: time.Now(),
	}
}
