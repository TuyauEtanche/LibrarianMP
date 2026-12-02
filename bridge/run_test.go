package main

import (
	"os"
	"path/filepath"
	"testing"
	"time"
)

// In the DLL a new session (mod reload) and "quit" must end the run, never the process.
func TestInProcessRunsRestartAndStop(t *testing.T) {
	inProcess = true
	defer func() { inProcess = false }()
	dir := t.TempDir()
	cfg := filepath.Join(dir, "config.json")
	os.WriteFile(cfg, []byte(`{"mode":"relay","servers":[{"server":"127.0.0.1:1","tls":false}]}`), 0o644)
	os.WriteFile(filepath.Join(dir, "session.txt"), []byte("s1"), 0o644)
	r1, err := start(dir, "s1", cfg)
	if err != nil {
		t.Fatal(err)
	}
	os.WriteFile(filepath.Join(dir, "session.txt"), []byte("s2"), 0o644)
	r2, err := start(dir, "s2", cfg)
	if err != nil {
		t.Fatal(err)
	}
	if !r1.stopped() || r2.stopped() {
		t.Fatalf("after a restart: old stopped=%v, new stopped=%v", r1.stopped(), r2.stopped())
	}
	os.WriteFile(filepath.Join(dir, "out.1.jsonl"), []byte(`{"t":"quit"}`+"\n"), 0o644)
	select {
	case <-r2.stop:
	case <-time.After(2 * time.Second):
		t.Fatal("quit did not end the run")
	}
	if _, err := start(dir, "s3", filepath.Join(dir, "missing.json")); err == nil {
		t.Fatal("a missing config.json should fail to start")
	}
}
