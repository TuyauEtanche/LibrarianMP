//go:build !windows

package main

// A stand-in for Steam on Linux, for the tests only (the game's Steam needs Windows). Several
// bridges (one per simulated game, each its own process) share a folder named by
// LMP_FAKE_STEAM; without it Steam is simply unavailable, as in a game with no Steam.
//
//	LMP_FAKE_STEAM_ID=<id>      this player's Steam id (default: random)
//	LMP_FAKE_NOFRIENDS=1        friendLobbies finds nothing: players meet only through the relay
//	<folder>/down               while this file exists every Steam message is lost (a Steam outage)
//
// Messages go to <folder>/msg.<to> as "<from> <base64>" lines; a lobby is <folder>/lobby.<id>.

import (
	"bytes"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"math/rand"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"syscall"
)

type fakeSteam struct {
	dir     string
	me      uint64
	off     int64
	events_ []steamEvent
}

func openSteam(cfg config) (steamNet, error) {
	dir := os.Getenv("LMP_FAKE_STEAM")
	if dir == "" {
		return nil, errors.New("Steam needs Windows")
	}
	os.MkdirAll(dir, 0o755)
	me, _ := strconv.ParseUint(os.Getenv("LMP_FAKE_STEAM_ID"), 10, 64)
	if me == 0 {
		me = 76561190000000000 + uint64(rand.Int63n(1<<30))
	}
	return &fakeSteam{dir: dir, me: me}, nil
}

func (f *fakeSteam) down() bool {
	_, err := os.Stat(filepath.Join(f.dir, "down"))
	return err == nil
}

func (f *fakeSteam) myID() uint64 { return f.me }

func (f *fakeSteam) personaName(id uint64) string { return fmt.Sprintf("Fake%d", id%10000) }

func (f *fakeSteam) send(to uint64, line []byte) {
	if f.down() {
		return
	}
	fh, err := os.OpenFile(filepath.Join(f.dir, fmt.Sprintf("msg.%d", to)), os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o644)
	if err != nil {
		return
	}
	defer fh.Close()
	fmt.Fprintf(fh, "%d %s\n", f.me, base64.StdEncoding.EncodeToString(line))
}

func (f *fakeSteam) receive() []steamMsg {
	fh, err := os.Open(filepath.Join(f.dir, fmt.Sprintf("msg.%d", f.me)))
	if err != nil {
		return nil
	}
	defer fh.Close()
	fh.Seek(f.off, 0)
	buf, _ := io.ReadAll(fh)
	// Only whole lines: the other game may be writing the last one right now.
	end := bytes.LastIndexByte(buf, '\n')
	if end < 0 {
		return nil
	}
	f.off += int64(end + 1)
	var out []steamMsg
	down := f.down()
	for _, line := range strings.Split(string(buf[:end]), "\n") {
		if down {
			continue // what arrives during an outage is lost
		}
		i := strings.IndexByte(line, ' ')
		if i < 0 {
			continue
		}
		from, err1 := strconv.ParseUint(line[:i], 10, 64)
		data, err2 := base64.StdEncoding.DecodeString(line[i+1:])
		if err1 == nil && err2 == nil {
			out = append(out, steamMsg{from: from, data: data})
		}
	}
	return out
}

func (f *fakeSteam) events(peers []uint64, hosting bool) []steamEvent {
	ev := f.events_
	f.events_ = nil
	return ev
}

func (f *fakeSteam) lobbyPath(l uint64) string {
	return filepath.Join(f.dir, fmt.Sprintf("lobby.%d", l))
}

func (f *fakeSteam) readLobby(l uint64) (map[string]string, bool) {
	b, err := os.ReadFile(f.lobbyPath(l))
	if err != nil {
		return nil, false
	}
	m := map[string]string{}
	for _, ln := range strings.Split(string(b), "\n") {
		if k, v, ok := strings.Cut(ln, "="); ok {
			m[k] = v
		}
	}
	return m, true
}

// locked runs fn while holding the fake Steam's lock: like Steam's servers, a lobby changes in one
// piece, never half-written or with one game's change overwriting another's.
func (f *fakeSteam) locked(fn func()) {
	fh, err := os.OpenFile(filepath.Join(f.dir, "lock"), os.O_CREATE|os.O_RDWR, 0o644)
	if err == nil {
		defer fh.Close()
		syscall.Flock(int(fh.Fd()), syscall.LOCK_EX)
		defer syscall.Flock(int(fh.Fd()), syscall.LOCK_UN)
	}
	fn()
}

func (f *fakeSteam) writeLobby(l uint64, m map[string]string) {
	keys := make([]string, 0, len(m))
	for k := range m {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	var sb strings.Builder
	for _, k := range keys {
		fmt.Fprintf(&sb, "%s=%s\n", k, m[k])
	}
	tmp := fmt.Sprintf("%s.%d.tmp", f.lobbyPath(l), f.me)
	if os.WriteFile(tmp, []byte(sb.String()), 0o644) == nil {
		os.Rename(tmp, f.lobbyPath(l))
	}
}

func (f *fakeSteam) friendLobbies(skip map[uint64]bool) []lobbyCand {
	if os.Getenv("LMP_FAKE_NOFRIENDS") != "" {
		return nil
	}
	files, _ := filepath.Glob(filepath.Join(f.dir, "lobby.*"))
	var out []lobbyCand
	for _, p := range files {
		id, err := strconv.ParseUint(strings.TrimPrefix(filepath.Base(p), "lobby."), 10, 64)
		if err != nil || skip[id] {
			continue
		}
		if m, ok := f.readLobby(id); ok {
			if owner, _ := strconv.ParseUint(m["owner"], 10, 64); owner != f.me && owner != 0 {
				out = append(out, lobbyCand{friend: owner, lobby: id})
			}
		}
	}
	sort.Slice(out, func(i, j int) bool { return out[i].friend < out[j].friend })
	return out
}

func (f *fakeSteam) joinLobby(l uint64) {
	var ok bool
	f.locked(func() {
		var m map[string]string
		if m, ok = f.readLobby(l); ok {
			m["members"] += "," + strconv.FormatUint(f.me, 10)
			f.writeLobby(l, m)
		}
	})
	f.events_ = append(f.events_, steamEvent{kind: evLobbyEntered, lobby: l, ok: ok})
}

func (f *fakeSteam) createLobby() {
	l := uint64(rand.Int63n(1<<40)) + 1
	f.locked(func() {
		f.writeLobby(l, map[string]string{"owner": strconv.FormatUint(f.me, 10), "members": strconv.FormatUint(f.me, 10)})
	})
	f.events_ = append(f.events_, steamEvent{kind: evLobbyCreated, lobby: l, ok: true})
}

func (f *fakeSteam) leaveLobby(l uint64) { f.locked(func() { f.leaveLobbyLocked(l) }) }

func (f *fakeSteam) leaveLobbyLocked(l uint64) {
	m, ok := f.readLobby(l)
	if !ok {
		return
	}
	if o, _ := strconv.ParseUint(m["owner"], 10, 64); o == f.me {
		os.Remove(f.lobbyPath(l))
		return
	}
	var keep []string
	for _, s := range strings.Split(m["members"], ",") {
		if s != "" && s != strconv.FormatUint(f.me, 10) {
			keep = append(keep, s)
		}
	}
	m["members"] = strings.Join(keep, ",")
	f.writeLobby(l, m)
}

func (f *fakeSteam) closeSession(id uint64) {}

func (f *fakeSteam) lobbyOwner(l uint64) uint64 {
	m, _ := f.readLobby(l)
	o, _ := strconv.ParseUint(m["owner"], 10, 64)
	return o
}

func (f *fakeSteam) lobbyData(l uint64, key string) string {
	m, _ := f.readLobby(l)
	return m["d."+key]
}

func (f *fakeSteam) setLobbyData(l uint64, key, val string) {
	f.locked(func() {
		if m, ok := f.readLobby(l); ok {
			m["d."+key] = val
			f.writeLobby(l, m)
		}
	})
}

func (f *fakeSteam) lobbyMembers(l uint64) []uint64 {
	m, _ := f.readLobby(l)
	var out []uint64
	for _, s := range strings.Split(m["members"], ",") {
		if n, err := strconv.ParseUint(s, 10, 64); err == nil {
			out = append(out, n)
		}
	}
	return out
}
