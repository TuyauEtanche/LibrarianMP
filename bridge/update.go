package main

// The mod's updater (DLL only). The mod asks it to check GitHub's latest release at boot; when the
// release is newer, the player is asked in game, and on yes the updater downloads the release's mod
// zip, checks it against the release's SHA256SUMS.txt, backs up the files it replaces into
// backup-<old version>/ and writes the new ones. The running game keeps the old scripts and DLL
// (the DLL's name carries its version, so the new one sits next to it), and the next start uses
// the new ones. config.json, the ipc folder and enabled.txt are never touched.
//
// Progress goes to <mod>/update/state.json, which the mod reads:
//   {"state":"checking|none|available|downloading|ready|error","current":..,"version":..,"msg":..}

import (
	"archive/zip"
	"bufio"
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"path"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"
)

const defaultUpdateURL = "https://api.github.com/repos/TuyauEtanche/LibrarianMP/releases/latest"

// tagVersion is a release tag's mod version: "v0.3.40-test" -> "0.3.40".
func tagVersion(tag string) string {
	v := strings.TrimPrefix(tag, "v")
	if i := strings.IndexByte(v, '-'); i >= 0 {
		v = v[:i]
	}
	return v
}

// parseReleases reads a release (releases/latest) or a list of them (releases?per_page=N, which
// includes pre-releases: the test channel) and returns the one with the highest version.
func parseReleases(b []byte) (*release, error) {
	var list []release
	if json.Unmarshal(b, &list) != nil {
		var one release
		if err := json.Unmarshal(b, &one); err != nil || one.Tag == "" {
			return nil, errors.New("unreadable release")
		}
		list = []release{one}
	}
	var best *release
	for i := range list {
		r := &list[i]
		if r.Draft || r.Tag == "" {
			continue
		}
		if best == nil || newerVersion(tagVersion(r.Tag), tagVersion(best.Tag)) {
			best = r
		}
	}
	if best == nil {
		return nil, errors.New("no release")
	}
	return best, nil
}

type release struct {
	Tag    string `json:"tag_name"`
	Draft  bool   `json:"draft"`
	Assets []struct {
		Name string `json:"name"`
		URL  string `json:"browser_download_url"`
	} `json:"assets"`
}

var upd struct {
	mu      sync.Mutex
	busy    bool
	root    string // the mod folder, Mods/LibrarianMP
	current string
	rel     *release
	version string
}

var httpClient = &http.Client{Timeout: 60 * time.Second}

func updState(state, version, msg string) {
	upd.mu.Lock()
	root, cur := upd.root, upd.current
	upd.mu.Unlock()
	dir := filepath.Join(root, "update")
	os.MkdirAll(dir, 0o755)
	b, _ := json.Marshal(map[string]string{"state": state, "current": cur, "version": version, "msg": msg})
	tmp := filepath.Join(dir, "state.json.tmp")
	if os.WriteFile(tmp, b, 0o644) == nil {
		os.Rename(tmp, filepath.Join(dir, "state.json"))
	}
	log.Printf("update: %s %s %s", state, version, msg)
}

// newerVersion reports whether dotted version a is above b ("0.3.40" > "0.3.9").
func newerVersion(a, b string) bool {
	pa, pb := strings.Split(strings.TrimPrefix(a, "v"), "."), strings.Split(strings.TrimPrefix(b, "v"), ".")
	for i := 0; i < len(pa) || i < len(pb); i++ {
		var x, y int
		if i < len(pa) {
			x, _ = strconv.Atoi(pa[i])
		}
		if i < len(pb) {
			y, _ = strconv.Atoi(pb[i])
		}
		if x != y {
			return x > y
		}
	}
	return false
}

func get(url string, max int64) ([]byte, error) {
	req, err := http.NewRequest("GET", url, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", "LibrarianMP-updater")
	req.Header.Set("Accept", "application/vnd.github+json")
	resp, err := httpClient.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return nil, fmt.Errorf("%s: HTTP %d", url, resp.StatusCode)
	}
	b, err := io.ReadAll(io.LimitReader(resp.Body, max+1))
	if err == nil && int64(len(b)) > max {
		err = errors.New("download too large")
	}
	return b, err
}

// updateCheck starts a check in the background. root is the mod folder.
func updateCheck(root, current, url string) int {
	upd.mu.Lock()
	if upd.busy {
		upd.mu.Unlock()
		return 3
	}
	upd.busy, upd.root, upd.current, upd.rel = true, root, current, nil
	upd.mu.Unlock()
	if url == "" {
		url = defaultUpdateURL
	}
	// The new state is written before this returns: the mod must never read the old one after
	// it has asked (it would act on "available" twice and miss how the download ended).
	updState("checking", "", "")
	go func() {
		defer func() { upd.mu.Lock(); upd.busy = false; upd.mu.Unlock() }()
		b, err := get(url, 4<<20)
		if err != nil {
			updState("error", "", err.Error())
			return
		}
		rel, err := parseReleases(b)
		if err != nil {
			updState("error", "", err.Error())
			return
		}
		v := tagVersion(rel.Tag)
		if !newerVersion(v, current) {
			updState("none", v, "")
			return
		}
		upd.mu.Lock()
		upd.rel, upd.version = rel, v
		upd.mu.Unlock()
		updState("available", v, "")
	}()
	return 0
}

// updateApply downloads and installs the release found by updateCheck, in the background.
func updateApply() int {
	upd.mu.Lock()
	if upd.busy || upd.rel == nil {
		upd.mu.Unlock()
		return 3
	}
	upd.busy = true
	rel, v, root, cur := upd.rel, upd.version, upd.root, upd.current
	upd.mu.Unlock()
	updState("downloading", v, "") // before returning: see updateCheck
	go func() {
		defer func() { upd.mu.Lock(); upd.busy = false; upd.mu.Unlock() }()
		if err := install(rel, v, root, cur); err != nil {
			updState("error", v, err.Error())
			return
		}
		updState("ready", v, "")
	}()
	return 0
}

func install(rel *release, v, root, cur string) error {
	zipName := "LibrarianMP-" + v + "-Mod.zip"
	var zipURL, sumsURL string
	for _, a := range rel.Assets {
		switch a.Name {
		case zipName:
			zipURL = a.URL
		case "SHA256SUMS.txt":
			sumsURL = a.URL
		}
	}
	if zipURL == "" || sumsURL == "" {
		return errors.New("the release has no " + zipName + " or SHA256SUMS.txt")
	}
	sums, err := get(sumsURL, 1<<20)
	if err != nil {
		return err
	}
	want := ""
	sc := bufio.NewScanner(bytes.NewReader(sums))
	for sc.Scan() {
		f := strings.Fields(sc.Text())
		if len(f) == 2 && strings.TrimPrefix(f[1], "*") == zipName {
			want = strings.ToLower(f[0])
		}
	}
	if want == "" {
		return errors.New("SHA256SUMS.txt does not list " + zipName)
	}
	data, err := get(zipURL, 200<<20)
	if err != nil {
		return err
	}
	got := sha256.Sum256(data)
	if hex.EncodeToString(got[:]) != want {
		return errors.New("the download does not match its checksum")
	}
	return installZip(data, root, cur)
}

// installZip writes the mod files from a release zip (Mods/LibrarianMP/...) into root.
func installZip(data []byte, root, cur string) error {
	zr, err := zip.NewReader(bytes.NewReader(data), int64(len(data)))
	if err != nil {
		return err
	}
	const prefix = "Mods/LibrarianMP/"
	type file struct {
		rel  string
		data []byte
	}
	var files []file
	for _, f := range zr.File {
		name := strings.ReplaceAll(f.Name, "\\", "/")
		if f.FileInfo().IsDir() || !strings.HasPrefix(name, prefix) {
			continue
		}
		rel := path.Clean(strings.TrimPrefix(name, prefix))
		if rel == "." || strings.HasPrefix(rel, "../") || rel == ".." || path.IsAbs(rel) || strings.Contains(rel, ":") {
			return errors.New("bad path in the zip: " + f.Name)
		}
		// The player's settings and runtime files stay as they are.
		if rel == "config.json" || rel == "enabled.txt" || strings.HasPrefix(rel, "ipc/") || strings.HasPrefix(rel, "update/") {
			continue
		}
		// Bridge files carry their version in their name: one already there is the same (and the
		// running one is locked), so it is left alone.
		if strings.HasPrefix(rel, "bridge/") {
			if _, err := os.Stat(filepath.Join(root, filepath.FromSlash(rel))); err == nil {
				continue
			}
		}
		rc, err := f.Open()
		if err != nil {
			return err
		}
		b, err := io.ReadAll(io.LimitReader(rc, 100<<20))
		rc.Close()
		if err != nil {
			return err
		}
		files = append(files, file{rel, b})
	}
	if len(files) == 0 {
		return errors.New("the zip has no mod files")
	}
	// Write everything next to its target first, then back up and swap, so a failed download or a
	// full disk leaves the old install whole.
	for _, f := range files {
		dst := filepath.Join(root, filepath.FromSlash(f.rel))
		os.MkdirAll(filepath.Dir(dst), 0o755)
		if err := os.WriteFile(dst+".new", f.data, 0o644); err != nil {
			for _, g := range files {
				os.Remove(filepath.Join(root, filepath.FromSlash(g.rel)) + ".new")
			}
			return err
		}
	}
	backup := filepath.Join(root, "backup-"+cur)
	for _, f := range files {
		dst := filepath.Join(root, filepath.FromSlash(f.rel))
		if old, err := os.ReadFile(dst); err == nil {
			bk := filepath.Join(backup, filepath.FromSlash(f.rel))
			if _, err := os.Stat(bk); err != nil { // keep the first backup of this version
				os.MkdirAll(filepath.Dir(bk), 0o755)
				os.WriteFile(bk, old, 0o644)
			}
		}
	}
	for _, f := range files {
		dst := filepath.Join(root, filepath.FromSlash(f.rel))
		if err := os.Rename(dst+".new", dst); err != nil {
			return fmt.Errorf("replacing %s: %v (the old files are in %s)", f.rel, err, backup)
		}
	}
	return nil
}
