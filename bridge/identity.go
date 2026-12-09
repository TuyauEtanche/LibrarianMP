package main

import (
	"crypto/sha256"
	"encoding/hex"
	"io"
	"log"
	"math/rand"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
)

// playerID is the player's lasting id: the number in <mod dir>/player-id.txt, made once. It is the
// hub key and the "pid" the relay sees, so a player keeps the same id across runs (reconnect by pid,
// plan M6). It is not authenticated (good enough between friends). If the file can't be written the
// id is random for this run only.
func playerID(dir string) uint64 {
	path := filepath.Join(dir, "player-id.txt")
	if b, err := os.ReadFile(path); err == nil {
		if n, err := strconv.ParseUint(strings.TrimSpace(string(b)), 10, 64); err == nil && n > 1 {
			return n | 1
		}
	}
	n := uint64(rand.Int63()) | 1
	if err := os.WriteFile(path, []byte(strconv.FormatUint(n, 10)+"\n"), 0o644); err != nil {
		log.Printf("identity: can't write %s: %v (id lasts this run only)", path, err)
	}
	return n
}

// BuildUnknown is what a game that cannot read its own executable sends as its build: never equal
// to anything, so nobody can join it and it can join nobody.
const BuildUnknown = "unknown"

var (
	buildOnce sync.Once
	buildVal  string
)

// buildID names the game build so players on different builds are refused before any save moves:
// the SHA-256 of the running executable (hex), or LMP_BUILD when set (tests). BuildUnknown when the
// executable can't be read; the relay and the host refuse that too, never accept it as a match.
func buildID() string {
	buildOnce.Do(func() {
		buildVal = computeBuild(os.Getenv("LMP_BUILD"), os.Executable)
	})
	return buildVal
}

func computeBuild(override string, exe func() (string, error)) string {
	if override != "" {
		return override
	}
	path, err := exe()
	if err != nil {
		log.Printf("identity: can't find the game executable: %v (build unknown)", err)
		return BuildUnknown
	}
	f, err := os.Open(path)
	if err != nil {
		log.Printf("identity: can't read %s: %v (build unknown)", path, err)
		return BuildUnknown
	}
	defer f.Close()
	h := sha256.New()
	if _, err := io.Copy(h, f); err != nil {
		log.Printf("identity: can't read %s: %v (build unknown)", path, err)
		return BuildUnknown
	}
	return hex.EncodeToString(h.Sum(nil))
}

// buildsMatch: both builds known and equal.
func buildsMatch(a, b string) bool {
	return a != "" && a != BuildUnknown && a == b
}
