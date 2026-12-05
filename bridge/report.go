package main

// Bug reports (the mod's lmp("report", zip, manifest)): one zip a player can send, written on a
// goroutine so the game never waits for it. The mod saves one by itself after 10 s of slow frames
// (perf.lua) and when the player presses Ctrl+F12. Nothing is uploaded.
//
// The manifest (JSON, from the mod) lists what goes in:
//   {"info": "...",                     -> info.txt (versions, map, session, frame summary, why)
//    "files": [{"path": "...", "as": "...", "tail": 2097152}, ...],
//    "config": "Mods/LibrarianMP/config.json"}  -> config.json with every password removed
// A file is cut to its last "tail" bytes when it is longer (0: whole). Missing files are noted in
// info.txt and skipped. The folder keeps the newest reportKeep zips.

import (
	"archive/zip"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
)

const reportKeep = 5

type reportFile struct {
	Path string `json:"path"`
	As   string `json:"as"`
	Tail int64  `json:"tail"`
}

type reportManifest struct {
	Info   string       `json:"info"`
	Files  []reportFile `json:"files"`
	Config string       `json:"config"`
}

var reportMu sync.Mutex // one report at a time

// startReport checks the manifest and writes the zip in the background. It returns 2 for bad
// arguments, 3 while another report is being written, else 0.
func startReport(zipPath, manifest string) int {
	var m reportManifest
	if zipPath == "" || json.Unmarshal([]byte(manifest), &m) != nil {
		return 2
	}
	if !reportMu.TryLock() {
		return 3
	}
	go func() {
		defer reportMu.Unlock()
		if err := writeReport(zipPath, m); err != nil {
			log.Printf("report: could not write %s: %v", zipPath, err)
			return
		}
		log.Printf("report: saved %s", zipPath)
		pruneReports(filepath.Dir(zipPath), reportKeep)
	}()
	return 0
}

func writeReport(zipPath string, m reportManifest) error {
	if err := os.MkdirAll(filepath.Dir(zipPath), 0o755); err != nil {
		return err
	}
	tmp := zipPath + ".part"
	f, err := os.Create(tmp)
	if err != nil {
		return err
	}
	z := zip.NewWriter(f)
	var notes []string
	add := func(name string, r io.Reader) error {
		w, err := z.CreateHeader(&zip.FileHeader{Name: name, Method: zip.Deflate, Modified: time.Now()})
		if err != nil {
			return err
		}
		_, err = io.Copy(w, r)
		return err
	}
	for _, rf := range m.Files {
		name := rf.As
		if name == "" {
			name = filepath.Base(rf.Path)
		}
		src, err := os.Open(rf.Path)
		if err != nil {
			notes = append(notes, fmt.Sprintf("%s: not included (%v)", name, err))
			continue
		}
		if st, err := src.Stat(); err == nil && rf.Tail > 0 && st.Size() > rf.Tail {
			src.Seek(-rf.Tail, io.SeekEnd)
			notes = append(notes, fmt.Sprintf("%s: last %d KB of %d KB", name, rf.Tail/1024, st.Size()/1024))
		}
		err = add(name, src)
		src.Close()
		if err != nil {
			z.Close()
			f.Close()
			os.Remove(tmp)
			return err
		}
	}
	if m.Config != "" {
		if b, err := os.ReadFile(m.Config); err != nil {
			notes = append(notes, fmt.Sprintf("config.json: not included (%v)", err))
		} else if clean, err := withoutPasswords(b); err != nil {
			notes = append(notes, "config.json: not included (not valid JSON)")
		} else {
			add("config.json", strings.NewReader(string(clean)))
		}
	}
	info := m.Info + "\n\nbridge " + NetVersion + ", report written " + time.Now().Format("2006-01-02 15:04:05") + "\n"
	if len(notes) > 0 {
		info += "\n" + strings.Join(notes, "\n") + "\n"
	}
	add("info.txt", strings.NewReader(info))
	if err := z.Close(); err != nil {
		f.Close()
		os.Remove(tmp)
		return err
	}
	if err := f.Close(); err != nil {
		os.Remove(tmp)
		return err
	}
	return os.Rename(tmp, zipPath)
}

// withoutPasswords drops every key holding a password or secret, at any depth.
func withoutPasswords(b []byte) ([]byte, error) {
	var v any
	if err := json.Unmarshal(b, &v); err != nil {
		return nil, err
	}
	var clean func(any) any
	clean = func(x any) any {
		switch t := x.(type) {
		case map[string]any:
			for k, val := range t {
				lk := strings.ToLower(k)
				if strings.Contains(lk, "pass") || strings.Contains(lk, "secret") || strings.Contains(lk, "token") {
					t[k] = "(removed)"
					continue
				}
				t[k] = clean(val)
			}
		case []any:
			for i := range t {
				t[i] = clean(t[i])
			}
		}
		return x
	}
	return json.MarshalIndent(clean(v), "", "  ")
}

// pruneReports keeps the newest keep report zips in dir.
func pruneReports(dir string, keep int) {
	ents, err := os.ReadDir(dir)
	if err != nil {
		return
	}
	var zips []string
	for _, e := range ents {
		if !e.IsDir() && strings.HasPrefix(e.Name(), "report-") && strings.HasSuffix(e.Name(), ".zip") {
			zips = append(zips, e.Name())
		}
	}
	sort.Strings(zips) // report-YYYYMMDD-HHMMSS-...: oldest first
	for len(zips) > keep {
		os.Remove(filepath.Join(dir, zips[0]))
		zips = zips[1:]
	}
}
