package main

import (
	"archive/zip"
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestNewerVersion(t *testing.T) {
	for _, c := range []struct {
		a, b string
		want bool
	}{{"0.3.40", "0.3.9", true}, {"v0.3.36", "0.3.36", false}, {"0.4", "0.3.99", true}, {"0.3.9", "0.3.10", false}} {
		if newerVersion(c.a, c.b) != c.want {
			t.Errorf("newerVersion(%s, %s) != %v", c.a, c.b, c.want)
		}
	}
}

func readState(t *testing.T, root string, want string) map[string]string {
	t.Helper()
	var st map[string]string
	for i := 0; i < 200; i++ {
		b, _ := os.ReadFile(filepath.Join(root, "update", "state.json"))
		json.Unmarshal(b, &st)
		if st["state"] == want || st["state"] == "error" {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	if st["state"] != want {
		t.Fatalf("state %v, want %s", st, want)
	}
	return st
}

// A newer release is found, checked against SHA256SUMS.txt and installed; settings stay.
func TestUpdateInstallsRelease(t *testing.T) {
	var zb bytes.Buffer
	zw := zip.NewWriter(&zb)
	for name, body := range map[string]string{
		"Mods/LibrarianMP/Scripts/main.lua":             "new main",
		"Mods/LibrarianMP/config.json":                  "release config",
		"Mods/LibrarianMP/enabled.txt":                  "",
		"Mods/LibrarianMP/bridge/LibrarianMP-Net-9.dll": "new dll",
		"Mods/LibrarianMP/bridge/LibrarianMP-Net-1.dll": "same name as the running one",
		"Mods/LibrarianMP/ipc/.keep":                    "x",
	} {
		w, _ := zw.Create(name)
		w.Write([]byte(body))
	}
	zw.Close()
	sum := sha256.Sum256(zb.Bytes())
	var srv *httptest.Server
	srv = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/latest":
			fmt.Fprintf(w, `{"tag_name":"v0.9.0","assets":[{"name":"LibrarianMP-0.9.0-Mod.zip","browser_download_url":"%s/zip"},{"name":"SHA256SUMS.txt","browser_download_url":"%s/sums"}]}`, srv.URL, srv.URL)
		case "/zip":
			w.Write(zb.Bytes())
		case "/sums":
			fmt.Fprintf(w, "%s  LibrarianMP-0.9.0-Mod.zip\n", hex.EncodeToString(sum[:]))
		}
	}))
	defer srv.Close()

	root := t.TempDir()
	os.MkdirAll(filepath.Join(root, "Scripts"), 0o755)
	os.MkdirAll(filepath.Join(root, "bridge"), 0o755)
	os.WriteFile(filepath.Join(root, "Scripts", "main.lua"), []byte("old main"), 0o644)
	os.WriteFile(filepath.Join(root, "config.json"), []byte("my config"), 0o644)
	os.WriteFile(filepath.Join(root, "bridge", "LibrarianMP-Net-1.dll"), []byte("running dll"), 0o644)

	if updateCheck(root, "0.3.36", srv.URL+"/latest") != 0 {
		t.Fatal("check refused")
	}
	if st := readState(t, root, "available"); st["version"] != "0.9.0" {
		t.Fatalf("version %q", st["version"])
	}
	for i := 0; updateApply() == 3 && i < 100; i++ {
		time.Sleep(10 * time.Millisecond)
	}
	readState(t, root, "ready")
	for f, want := range map[string]string{
		"Scripts/main.lua":               "new main",
		"config.json":                    "my config",
		"bridge/LibrarianMP-Net-9.dll":   "new dll",
		"bridge/LibrarianMP-Net-1.dll":   "running dll",
		"backup-0.3.36/Scripts/main.lua": "old main",
	} {
		b, _ := os.ReadFile(filepath.Join(root, filepath.FromSlash(f)))
		if string(b) != want {
			t.Errorf("%s = %q, want %q", f, b, want)
		}
	}
	if _, err := os.Stat(filepath.Join(root, "ipc")); err == nil {
		t.Error("ipc/ was written")
	}

	// A release that is not newer is reported as none; a bad checksum is refused.
	if updateCheck(root, "0.9.0", srv.URL+"/latest") != 0 {
		t.Fatal("check refused")
	}
	readState(t, root, "none")
	sum[0] ^= 1
	updateCheck(root, "0.3.36", srv.URL+"/latest")
	readState(t, root, "available")
	for i := 0; updateApply() == 3 && i < 100; i++ {
		time.Sleep(10 * time.Millisecond)
	}
	if st := readState(t, root, "error"); !strings.Contains(st["msg"], "checksum") {
		t.Fatalf("bad checksum not refused: %v", st)
	}
}

// The test channel lists releases and pre-releases; the highest version wins, drafts never.
func TestParseReleasesPicksNewest(t *testing.T) {
	r, err := parseReleases([]byte(`[{"tag_name":"v0.3.38"},{"tag_name":"v0.3.41-test","draft":true},{"tag_name":"v0.3.40-test"},{"tag_name":"v0.3.39"}]`))
	if err != nil || r.Tag != "v0.3.40-test" || tagVersion(r.Tag) != "0.3.40" {
		t.Fatalf("got %+v, %v", r, err)
	}
	if r, err := parseReleases([]byte(`{"tag_name":"v0.3.22"}`)); err != nil || r.Tag != "v0.3.22" {
		t.Fatalf("single release: %+v, %v", r, err)
	}
}
