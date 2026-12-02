//go:build windows

package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
)

// relaunch starts the game again a few seconds after it closes: a hidden cmd.exe waits, then
// starts it. A game folder with steam_appid.txt next to the exe (a copy of the game for testing)
// is started from its own exe; the Steam install through steam://rungameid/<app>, as Steam would.
// The mod quits the game right after calling this.
func relaunch(appID string) int {
	if appID == "" {
		appID = "4197610"
	}
	for _, c := range appID {
		if c < '0' || c > '9' {
			return 2
		}
	}
	target := "steam://rungameid/" + appID
	if exe, err := os.Executable(); err == nil && !strings.ContainsAny(exe, "\"%") {
		if _, err := os.Stat(filepath.Join(filepath.Dir(exe), "steam_appid.txt")); err == nil {
			target = exe
		}
	}
	cmd := exec.Command("cmd.exe")
	// /s: cmd keeps everything between the outer quotes as written (paths with spaces and "!").
	cmd.SysProcAttr = &syscall.SysProcAttr{
		CmdLine:       `cmd.exe /d /s /c "ping -n 9 127.0.0.1 >nul & start "" "` + target + `""`,
		HideWindow:    true,
		CreationFlags: 0x08000000 | 0x00000008, // CREATE_NO_WINDOW | DETACHED_PROCESS
	}
	if err := cmd.Start(); err != nil {
		return 1
	}
	cmd.Process.Release()
	return 0
}
