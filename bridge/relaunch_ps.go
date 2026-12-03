package main

// PowerShell scripts for relaunch (relaunch_windows.go); plain Go so the tests run anywhere.

import (
	"encoding/base64"
	"fmt"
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

// relaunchScripts returns the helper's script and the launcher's script that creates it via WMI.
func relaunchScripts(pid int, target string) (helper, launcher string) {
	helper = fmt.Sprintf(
		"Wait-Process -Id %d -Timeout 60 -ErrorAction SilentlyContinue; "+
			"if (Get-Process -Id %d -ErrorAction SilentlyContinue) { exit 1 }; "+
			"Start-Sleep -Seconds 4; Start-Process %s", pid, pid, psQuote(target))
	cmdline := "powershell.exe -NoProfile -NonInteractive -WindowStyle Hidden -EncodedCommand " + encodePS(helper)
	launcher = "$si = New-CimInstance -ClassName Win32_ProcessStartup -ClientOnly -Property @{ShowWindow=[uint16]0}; " +
		"$r = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{CommandLine=" +
		psQuote(cmdline) + "; ProcessStartupInformation=$si}; exit [int]$r.ReturnValue"
	return helper, launcher
}
