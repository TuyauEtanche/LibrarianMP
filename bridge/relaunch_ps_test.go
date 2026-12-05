package main

import (
	"encoding/base64"
	"strings"
	"testing"
	"unicode/utf16"
)

func decodePS(t *testing.T, b64 string) string {
	b, err := base64.StdEncoding.DecodeString(b64)
	if err != nil || len(b)%2 != 0 {
		t.Fatalf("bad encoding: %v", err)
	}
	u := make([]uint16, len(b)/2)
	for i := range u {
		u[i] = uint16(b[2*i]) | uint16(b[2*i+1])<<8
	}
	return string(utf16.Decode(u))
}

func TestRelaunchScripts(t *testing.T) {
	target := `D:\Games\Librarian Tidy Up the Arcane Library!\it's\Librarian.exe`
	helper, launcher := relaunchScripts(4242, target, "")
	if !strings.Contains(helper, "Wait-Process -Id 4242 -Timeout 60") || !strings.Contains(helper, "Get-Process -Id 4242") {
		t.Fatalf("helper does not wait for the game: %s", helper)
	}
	if !strings.HasSuffix(helper, `Start-Process -WorkingDirectory 'D:\Games\Librarian Tidy Up the Arcane Library!\it''s' 'D:\Games\Librarian Tidy Up the Arcane Library!\it''s\Librarian.exe'`) {
		t.Fatalf("target not quoted as written: %s", helper)
	}
	if strings.Count(launcher, "'") != 2 {
		t.Fatalf("the launcher's only literal should be the command line: %s", launcher)
	}
	i := strings.Index(launcher, "-EncodedCommand ")
	j := strings.Index(launcher[i:], "'")
	if got := decodePS(t, launcher[i+len("-EncodedCommand "):i+j]); got != helper {
		t.Fatalf("helper did not survive encoding:\n%s\n%s", got, helper)
	}
	if got := decodePS(t, encodePS("é ✓ 𝄞")); got != "é ✓ 𝄞" {
		t.Fatalf("utf-16 round trip: %q", got)
	}
}

func TestRelaunchTarget(t *testing.T) {
	exe := `D:\Games\Librarian Tidy Up the Arcane Library!\Librarian\Binaries\Win64\Librarian-Win64-Shipping.exe`
	env := func(m map[string]string) func(string) string { return func(k string) string { return m[k] } }
	steam := env(map[string]string{"SteamGameId": "4197610", "SteamAppId": "4197610"})
	direct := env(map[string]string{"SteamAppId": "4197610"}) // the game itself may set SteamAppId
	cases := []struct {
		name   string
		exe    string
		appID  bool
		getenv func(string) string
		want   string
	}{
		{"started by Steam", exe, false, steam, "steam://rungameid/4197610"},
		{"started by Steam (SteamClientLaunch)", exe, false, env(map[string]string{"SteamClientLaunch": "1"}), "steam://rungameid/4197610"},
		{"started from the exe", exe, false, direct, exe},
		{"started from the exe, nothing set", exe, false, env(nil), exe},
		{"test copy (steam_appid.txt)", exe, true, steam, exe},
		{"exe unknown", "", false, direct, "steam://rungameid/4197610"},
		{"exe path PowerShell can't take", `D:\odd"name\game.exe`, false, direct, "steam://rungameid/4197610"},
	}
	for _, c := range cases {
		if got := relaunchTarget("4197610", c.exe, c.appID, c.getenv); got != c.want {
			t.Errorf("%s: got %q, want %q", c.name, got, c.want)
		}
	}
	// An exe starts from its own folder, as Windows does for a double-click; Steam needs none.
	helper, _ := relaunchScripts(7, exe, "")
	if !strings.Contains(helper, `Start-Process -WorkingDirectory 'D:\Games\Librarian Tidy Up the Arcane Library!\Librarian\Binaries\Win64' `) {
		t.Fatalf("no working directory for the exe: %s", helper)
	}
	helper, _ = relaunchScripts(7, "steam://rungameid/4197610", "")
	if strings.Contains(helper, "WorkingDirectory") {
		t.Fatalf("working directory for a steam:// start: %s", helper)
	}
}

func TestRelaunchCopiesUIPak(t *testing.T) {
	target := `D:\Games\Librarian\Librarian\Binaries\Win64\Librarian-Win64-Shipping.exe`
	ui := uiCopy(`D:\Games\it's\Mods\LibrarianMP\ui`, `D:\Games\it's\Content\Paks\LogicMods`)
	helper, _ := relaunchScripts(7, target, ui)
	wait := strings.Index(helper, "Wait-Process")
	copyAt := strings.Index(helper, "Copy-Item")
	start := strings.Index(helper, "Start-Process")
	if wait < 0 || copyAt < wait || start < copyAt {
		t.Fatalf("the pak must be copied after the game closed and before it starts again: %s", helper)
	}
	for _, n := range uiPakNames {
		if !strings.Contains(helper, n) {
			t.Fatalf("%s not copied: %s", n, helper)
		}
	}
	if !strings.Contains(helper, "it''s") {
		t.Fatalf("paths not quoted: %s", helper)
	}
	if uiCopy("", "x") != "" {
		t.Fatal("no source: no step")
	}
}
