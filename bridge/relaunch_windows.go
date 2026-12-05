//go:build windows

package main

import (
	"log"
	"os"
	"os/exec"
	"path/filepath"
	"syscall"
)

// relaunch starts the game again once it has closed. The mod quits the game right after calling
// this. A game Steam started goes through steam://rungameid/<app>, as Steam would; a game started
// from its exe (not by Steam), or a test copy with steam_appid.txt next to the exe, from its exe.
//
// The waiting helper must not be a child of the game: Steam counts every process the game
// started as the game, so a child asking Steam to start the game is ignored while it lives,
// and it then waits forever (0.3.42). So a short-lived PowerShell asks WMI to create the helper:
// WMI's own service starts it, outside the game's process tree. The helper (hidden PowerShell)
// waits for the game's process to end, gives Steam a few seconds, starts the game and exits. If
// the game is still running after 60 s it gives up and exits. Without PowerShell (Wine/Proton),
// the old cmd helper is used.
func relaunch(appID string) int {
	if appID == "" {
		appID = "4197610"
	}
	for _, c := range appID {
		if c < '0' || c > '9' {
			return 2
		}
	}
	exe, err := os.Executable()
	if err != nil {
		exe = ""
	}
	hasAppID := false
	if exe != "" {
		_, err := os.Stat(filepath.Join(filepath.Dir(exe), "steam_appid.txt"))
		hasAppID = err == nil
	}
	target := relaunchTarget(appID, exe, hasAppID, os.Getenv)
	log.Printf("update: restarting through %s (started by Steam: %v)", target, launchedBySteam(os.Getenv))
	ui := ""
	if exe != "" {
		// Win64 -> Binaries -> Librarian: the game's Content folder.
		win64 := filepath.Dir(exe)
		ui = uiCopy(filepath.Join(win64, "Mods", "LibrarianMP", "ui"),
			filepath.Join(filepath.Dir(filepath.Dir(win64)), "Content", "Paks", "LogicMods"))
	}
	if relaunchWMI(os.Getpid(), target, ui) == nil {
		return 0
	}
	return relaunchCmd(target)
}

func relaunchWMI(pid int, target, ui string) error {
	_, launcher := relaunchScripts(pid, target, ui)
	cmd := exec.Command("powershell.exe", "-NoProfile", "-NonInteractive", "-EncodedCommand", encodePS(launcher))
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: 0x08000000} // CREATE_NO_WINDOW
	// Wait for the launcher (a second or two): its exit code says whether WMI created the helper.
	return cmd.Run()
}

// relaunchCmd is the old helper, a child of the game: kept for systems without PowerShell.
func relaunchCmd(target string) int {
	cmd := exec.Command("cmd.exe")
	// /s: cmd keeps everything between the outer quotes as written (paths with spaces and "!").
	cmd.SysProcAttr = &syscall.SysProcAttr{
		CmdLine:       `cmd.exe /d /s /c "ping -n 9 127.0.0.1 >nul & start "" "` + target + `""`,
		HideWindow:    true,
		CreationFlags: 0x08000000, // CREATE_NO_WINDOW (ping then shares cmd's hidden console)
	}
	if err := cmd.Start(); err != nil {
		return 1
	}
	cmd.Process.Release()
	return 0
}
