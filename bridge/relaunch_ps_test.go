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
	helper, launcher := relaunchScripts(4242, target)
	if !strings.Contains(helper, "Wait-Process -Id 4242 -Timeout 60") || !strings.Contains(helper, "Get-Process -Id 4242") {
		t.Fatalf("helper does not wait for the game: %s", helper)
	}
	if !strings.HasSuffix(helper, `Start-Process 'D:\Games\Librarian Tidy Up the Arcane Library!\it''s\Librarian.exe'`) {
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
