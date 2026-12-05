package main

// PowerShell scripts for relaunch (relaunch_windows.go); plain Go so the tests run anywhere.

import (
	"encoding/base64"
	"fmt"
	"path/filepath"
	"strings"
	"unicode/utf16"
)

// encodePS gives PowerShell's -EncodedCommand form of a script (base64 of UTF-16LE), so no
// quoting is needed anywhere on the way.
func encodePS(script string) string {
	u := utf16.Encode([]rune(script))
	b := make([]byte, 2*len(u))
	for i, c := range u {
		b[2*i], b[2*i+1] = byte(c), byte(c>>8)
	}
	return base64.StdEncoding.EncodeToString(b)
}

// psQuote is a PowerShell single-quoted string literal (taken as written; ' doubled).
func psQuote(s string) string { return "'" + strings.ReplaceAll(s, "'", "''") + "'" }

// workDir starts an exe from its own folder, as Windows does for a shortcut or a double-click.
func workDir(target string) string {
	if strings.HasPrefix(target, "steam://") {
		return ""
	}
	i := strings.LastIndexAny(target, `\/`)
	if i <= 0 {
		return ""
	}
	return "-WorkingDirectory " + psQuote(target[:i]) + " "
}

// launchedBySteam reports whether Steam started this game: Steam sets these in the environment of
// the games it launches. A game started from its exe (a desktop shortcut, the folder) has neither.
func launchedBySteam(getenv func(string) string) bool {
	return getenv("SteamGameId") != "" || getenv("SteamClientLaunch") == "1"
}

// relaunchTarget is what the restart starts: the game's own exe for a game not started by Steam
// (as the player started it) or for a test copy (steam_appid.txt next to the exe), else Steam's
// steam://rungameid/<app>, as Steam would. exe is "" when unknown (then Steam).
func relaunchTarget(appID, exe string, hasAppIDFile bool, getenv func(string) string) string {
	if exe != "" && !strings.ContainsAny(exe, "\"%") && (hasAppIDFile || !launchedBySteam(getenv)) {
		return exe
	}
	return "steam://rungameid/" + appID
}

// uiPakNames are the UI pak's files (ui/pak, docs/ui-kit.md).
var uiPakNames = []string{"LibrarianMP.pak", "LibrarianMP.utoc", "LibrarianMP.ucas"}

// uiCopy is the helper's step that installs the UI pak once the game has closed: the game mounts
// paks only at start and keeps them locked, so an update's new pak (Mods/LibrarianMP/ui) can only
// replace the one in Content/Paks/LogicMods between two runs. "" when there is nothing to copy.
func uiCopy(src, dst string) string {
	if src == "" || dst == "" {
		return ""
	}
	var b strings.Builder
	b.WriteString("if (Test-Path -LiteralPath " + psQuote(filepath.Join(src, uiPakNames[0])) + ") { ")
	b.WriteString("New-Item -ItemType Directory -Force -Path " + psQuote(dst) + " | Out-Null; ")
	for _, n := range uiPakNames {
		b.WriteString("Copy-Item -LiteralPath " + psQuote(filepath.Join(src, n)) + " -Destination " +
			psQuote(filepath.Join(dst, n)) + " -Force -ErrorAction SilentlyContinue; ")
	}
	b.WriteString("}; ")
	return b.String()
}

// relaunchScripts returns the helper's script and the launcher's script that creates it via WMI.
// ui is uiCopy's step ("" for none), run after the game has closed and before it starts again.
func relaunchScripts(pid int, target, ui string) (helper, launcher string) {
	helper = fmt.Sprintf(
		"Wait-Process -Id %d -Timeout 60 -ErrorAction SilentlyContinue; "+
			"if (Get-Process -Id %d -ErrorAction SilentlyContinue) { exit 1 }; "+
			"%sStart-Sleep -Seconds 4; Start-Process %s%s", pid, pid, ui, workDir(target), psQuote(target))
	cmdline := "powershell.exe -NoProfile -NonInteractive -WindowStyle Hidden -EncodedCommand " + encodePS(helper)
	launcher = "$si = New-CimInstance -ClassName Win32_ProcessStartup -ClientOnly -Property @{ShowWindow=[uint16]0}; " +
		"$r = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{CommandLine=" +
		psQuote(cmdline) + "; ProcessStartupInformation=$si}; exit [int]$r.ReturnValue"
	return helper, launcher
}
