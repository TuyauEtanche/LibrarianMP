package main

import (
	"archive/zip"
	"encoding/json"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func readZip(t *testing.T, path string) map[string]string {
	t.Helper()
	z, err := zip.OpenReader(path)
	if err != nil {
		t.Fatalf("open %s: %v", path, err)
	}
	defer z.Close()
	out := map[string]string{}
	for _, f := range z.File {
		r, _ := f.Open()
		b, _ := io.ReadAll(r)
		r.Close()
		out[f.Name] = string(b)
	}
	return out
}

func waitReport(t *testing.T) {
	t.Helper()
	for i := 0; i < 200; i++ {
		if reportMu.TryLock() {
			reportMu.Unlock()
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal("the report never finished")
}

func TestReportZip(t *testing.T) {
	d := t.TempDir()
	logPath := filepath.Join(d, "UE4SS.log")
	os.WriteFile(logPath, []byte(strings.Repeat("old line\n", 1000)+"LAST LINE\n"), 0o644)
	os.WriteFile(filepath.Join(d, "bridge.log"), []byte("bridge says hi\n"), 0o644)
	cfgPath := filepath.Join(d, "config.json")
	os.WriteFile(cfgPath, []byte(`{"name":"Ada","password":"hunter2","servers":[{"server":"x:1","pass":"p2"}],"lobby_password":"lp","dev_mode":true}`), 0o644)
	m, _ := json.Marshal(reportManifest{
		Info: "LibrarianMP 9.9.9, why: lag",
		Files: []reportFile{
			{Path: logPath, As: "UE4SS.log", Tail: 100},
			{Path: filepath.Join(d, "bridge.log")},
			{Path: filepath.Join(d, "missing.txt"), As: "slow-frames.txt"},
		},
		Config: cfgPath,
	})
	zp := filepath.Join(d, "reports", "report-20261204-140000-lag.zip")
	if r := startReport(zp, string(m)); r != 0 {
		t.Fatalf("startReport = %d", r)
	}
	waitReport(t)
	files := readZip(t, zp)
	if got := files["UE4SS.log"]; len(got) != 100 || !strings.HasSuffix(got, "LAST LINE\n") {
		t.Errorf("a long log keeps its last bytes only, got %d bytes %q", len(got), got[len(got)-20:])
	}
	if files["bridge.log"] != "bridge says hi\n" {
		t.Errorf("bridge.log = %q", files["bridge.log"])
	}
	cfg := files["config.json"]
	for _, secret := range []string{"hunter2", "p2", "lp"} {
		if strings.Contains(cfg, secret) {
			t.Errorf("config.json still holds a password (%s): %s", secret, cfg)
		}
	}
	if !strings.Contains(cfg, `"Ada"`) || !strings.Contains(cfg, `"x:1"`) {
		t.Errorf("config.json lost its other settings: %s", cfg)
	}
	info := files["info.txt"]
	if !strings.Contains(info, "why: lag") || !strings.Contains(info, "slow-frames.txt: not included") ||
		!strings.Contains(info, "UE4SS.log: last 0 KB") {
		t.Errorf("info.txt = %q", info)
	}
	if _, err := os.Stat(zp + ".part"); err == nil {
		t.Errorf("the partial file was left behind")
	}
	if startReport("", "{}") != 2 || startReport(zp, "not json") != 2 {
		t.Errorf("bad arguments are refused")
	}
}

func TestReportBusyAndPrune(t *testing.T) {
	d := t.TempDir()
	reportMu.Lock()
	if r := startReport(filepath.Join(d, "report-x.zip"), "{}"); r != 3 {
		t.Errorf("a second report while one is written: got %d, want 3", r)
	}
	reportMu.Unlock()
	for i := 0; i < 7; i++ {
		os.WriteFile(filepath.Join(d, "report-2026120"+string(rune('0'+i))+".zip"), nil, 0o644)
	}
	os.WriteFile(filepath.Join(d, "keep-me.txt"), nil, 0o644)
	pruneReports(d, 5)
	ents, _ := os.ReadDir(d)
	var names []string
	for _, e := range ents {
		names = append(names, e.Name())
	}
	got := strings.Join(names, " ")
	if got != "keep-me.txt report-20261202.zip report-20261203.zip report-20261204.zip report-20261205.zip report-20261206.zip" {
		t.Errorf("after pruning: %s", got)
	}
}

func TestLinkHealth(t *testing.T) {
	now := time.Unix(1000, 0)
	var sent [][]byte
	l := newLink(7, "Ada", now)
	l.send = func(r routeID, line []byte) { sent = append(sent, line) }
	l.deliver = func([]byte) {}
	l.usable = func(routeID) bool { return true }
	l.closed = func(routeID) {}
	l.setActive(routeRelay, now)
	for i := 0; i < 6; i++ {
		l.sendLine([]byte(`{"t":"pose"}`), now)
	}
	l.ackUpTo(4, now.Add(80*time.Millisecond))
	l.resendUpTo(10, now)
	l.receive(routeRelay, []byte(`{"t":"f","q":1,"a":4,"d":{"t":"pose"}}`), now)
	l.receive(routeRelay, []byte(`{"t":"f","q":3,"a":4,"d":{"t":"pose"}}`), now) // after a gap: held
	h := l.health(now.Add(time.Second), 2)
	for _, want := range []string{"Ada via relay", "in 0.5/s", "out 3.0/s", "resent 2", "waiting for ack 2", "ack time 80 ms (worst 80)", "held after a gap 1", "heard 1.0 s ago"} {
		if !strings.Contains(h, want) {
			t.Errorf("health line %q lacks %q", h, want)
		}
	}
	if h2 := l.health(now.Add(2*time.Second), 1); !strings.Contains(h2, "out 0.0/s, resent 0") || !strings.Contains(h2, "ack time 0 ms (worst 0)") {
		t.Errorf("counters start again after a health line: %q", h2)
	}
}
