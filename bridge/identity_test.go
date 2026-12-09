package main

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"os"
	"path/filepath"
	"testing"
)

func TestPlayerIDLasts(t *testing.T) {
	dir := t.TempDir()
	a := playerID(dir)
	if a == 0 || a&1 == 0 {
		t.Fatalf("bad id %d", a)
	}
	if b := playerID(dir); b != a {
		t.Fatalf("id changed between runs: %d then %d", a, b)
	}
}

func TestPlayerIDRecovers(t *testing.T) {
	for _, bad := range []string{"", "not a number", "-4", "0", "1", "99999999999999999999999"} {
		dir := t.TempDir()
		os.WriteFile(filepath.Join(dir, "player-id.txt"), []byte(bad), 0o644)
		a := playerID(dir)
		if a <= 1 || a&1 == 0 {
			t.Fatalf("%q: bad id %d", bad, a)
		}
		if b := playerID(dir); b != a {
			t.Fatalf("%q: the repaired file did not keep the id: %d then %d", bad, a, b)
		}
	}
	// A folder that doesn't exist: still an id (for this run), no crash.
	if a := playerID(filepath.Join(t.TempDir(), "missing", "dir")); a <= 1 {
		t.Fatalf("no id without a writable folder: %d", a)
	}
}

func TestComputeBuild(t *testing.T) {
	dir := t.TempDir()
	exe := filepath.Join(dir, "game.exe")
	os.WriteFile(exe, []byte("some executable bytes"), 0o644)
	sum := sha256.Sum256([]byte("some executable bytes"))
	if got := computeBuild("", func() (string, error) { return exe, nil }); got != hex.EncodeToString(sum[:]) {
		t.Fatalf("build is not the executable's SHA-256: %s", got)
	}
	if got := computeBuild("test-build", func() (string, error) { return exe, nil }); got != "test-build" {
		t.Fatalf("LMP_BUILD ignored: %s", got)
	}
	if got := computeBuild("", func() (string, error) { return "", errors.New("no exe") }); got != BuildUnknown {
		t.Fatalf("unreadable executable gave %q, want unknown", got)
	}
	if got := computeBuild("", func() (string, error) { return filepath.Join(dir, "nope"), nil }); got != BuildUnknown {
		t.Fatalf("missing executable gave %q, want unknown", got)
	}
}

func TestBuildsMatch(t *testing.T) {
	for _, c := range []struct {
		a, b string
		want bool
	}{{"x", "x", true}, {"x", "y", false}, {"", "", false}, {BuildUnknown, BuildUnknown, false}, {"x", "", false}, {"x", BuildUnknown, false}} {
		if buildsMatch(c.a, c.b) != c.want {
			t.Errorf("buildsMatch(%q, %q) != %v", c.a, c.b, c.want)
		}
	}
}
