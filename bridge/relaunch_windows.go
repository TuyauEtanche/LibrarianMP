//go:build windows

package main

import (
	"os/exec"
	"syscall"
)

// relaunch starts the game again through Steam a few seconds after it closes: a hidden cmd.exe
// waits, then opens steam://rungameid/<app>. The mod quits the game right after calling this.
func relaunch(appID string) int {
	if appID == "" {
		appID = "4197610"
	}
	for _, c := range appID {
		if c < '0' || c > '9' {
			return 2
		}
	}
	cmd := exec.Command("cmd.exe", "/c", "ping -n 9 127.0.0.1 >nul & start \"\" steam://rungameid/"+appID)
	const createNoWindow, detached = 0x08000000, 0x00000008
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: createNoWindow | detached}
	if err := cmd.Start(); err != nil {
		return 1
	}
	cmd.Process.Release()
	return 0
}
