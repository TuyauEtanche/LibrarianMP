// LibrarianMP bridge: the mod's networking, built as a Lua C module the mod loads into the game
// (LibrarianMP-Net-<NetVersion>.dll, build tag "dll", see dll.go). It connects the UE4SS Lua mod to
// Steam and the relay.
//
// The mod and the bridge talk through files in the ipc folder:
//
//	out.<gen>.jsonl  Lua appends one JSON message per line; the bridge tails it and sends it on.
//	in.<gen>.jsonl   the bridge appends what arrives; Lua tails it.
//	session.txt      written by Lua before it starts the bridge. A run whose session no longer
//	                 matches ends, so a mod reload never leaves two runs going.
//
// When a file passes ~1 MB the writer appends {"t":"rotate","gen":N+1} and continues in the next
// generation; the reader follows and deletes the old file.
//
// The bridge runs inside the game process: nothing may call os.Exit or log.Fatal (it would close
// the game). stopRun ends the run instead, and the DLL stays loaded.
package main

import (
	"bytes"
	"crypto/tls"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

const (
	NetVersion  = "0.9.3" // the DLL (main.lua NET_VERSION)
	rotateBytes = 1 << 20
)

type endpoint struct {
	Server string `json:"server"` // host:port
	TLS    bool   `json:"tls"`
}

type config struct {
	modVer     string     // the mod's version (ipc/mod_version.txt), not from config.json
	Mode       string     `json:"mode"`        // dev_mode only: "relay" skips Steam; otherwise Steam and the relay at once
	SteamAppID uint32     `json:"steam_appid"` // 0 = detect
	Server     string     `json:"server"`      // host:port (used when servers is empty)
	TLS        bool       `json:"tls"`
	Servers    []endpoint `json:"servers"` // tried in order, e.g. LAN first, then Funnel
	Password   string     `json:"password"`
	Room       string     `json:"room"`
	Name       string     `json:"name"`

	Route         string `json:"route"`          // "auto" (default), "steam" (prefer Steam) or "relay" (relay only)
	AllowRelay    *bool  `json:"allow_relay"`    // host: let players use the relay route (default true)
	MaxPlayers    int    `json:"max_players"`    // host: 2 to 8 (default 4)
	LobbyName     string `json:"lobby_name"`     // host: shown in the relay's lobby list (default "<name>'s Library")
	LobbyPassword string `json:"lobby_password"` // host: the password asked when who_can_join is "password"
	Hosting       *bool  `json:"hosting"`        // open a session when the level loads (default true); false: only join
	WhoCanJoin    string `json:"who_can_join"`   // host: "anyone" (on the relay), "password", "friends" (Steam only)
}

var (
	ipcDir  string
	session string

	inMu  sync.Mutex
	inGen = 1
	inF   *os.File
	inLen int64

	runMu sync.Mutex
	cur   *run // the current run; an older run's goroutines see it replaced and stop
)

// run is one session of the bridge: its goroutines end when stop is closed.
type run struct {
	stop chan struct{}
	once sync.Once
}

func (r *run) end() { r.once.Do(func() { close(r.stop) }) }
func (r *run) stopped() bool {
	select {
	case <-r.stop:
		return true
	default:
		return false
	}
}

// sleep waits d, or less if the run ends; it reports whether the run is still going.
func (r *run) sleep(d time.Duration) bool {
	select {
	case <-r.stop:
		return false
	case <-time.After(d):
		return true
	}
}

// stopRun ends the current run: its goroutines stop and the DLL stays loaded.
func stopRun(why string) {
	log.Printf("stopping: %s", why)
	runMu.Lock()
	r := cur
	runMu.Unlock()
	if r != nil {
		r.end()
	}
}

// dirMu guards ipcDir and session: an earlier run's goroutines may still be reading them while
// the next run starts.
var dirMu sync.RWMutex

func curDir() string {
	dirMu.RLock()
	defer dirMu.RUnlock()
	return ipcDir
}

// Lines between the mod and the bridge, for the health line (room.go).
var statToLua, statFromLua atomic.Int64

func pathIn(g int) string  { return filepath.Join(curDir(), fmt.Sprintf("in.%d.jsonl", g)) }
func pathOut(g int) string { return filepath.Join(curDir(), fmt.Sprintf("out.%d.jsonl", g)) }

// toLua appends one line to the inbox the mod reads.
func toLua(line []byte) {
	line = bytes.TrimRight(line, "\r\n")
	if len(line) == 0 {
		return
	}
	inMu.Lock()
	defer inMu.Unlock()
	if inF == nil {
		f, err := os.OpenFile(pathIn(inGen), os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o644)
		if err != nil {
			log.Printf("open inbox: %v", err)
			return
		}
		inF = f
		if st, err := f.Stat(); err == nil {
			inLen = st.Size()
		}
	}
	n, _ := inF.Write(append(line, '\n'))
	inLen += int64(n)
	statToLua.Add(1)
	if inLen > rotateBytes {
		inGen++
		inF.Write([]byte(fmt.Sprintf("{\"t\":\"rotate\",\"gen\":%d}\n", inGen)))
		inF.Close()
		inF = nil
		inLen = 0
	}
}

func status(state, msg string) {
	b, _ := json.Marshal(map[string]any{"t": "net", "state": state, "msg": msg, "bridge": NetVersion})
	toLua(b)
}

// tailOut follows the mod's outbox files and hands complete lines to send.
func tailOut(r *run, send func([]byte)) {
	gen := 1
	var off int64
	var partial []byte
	buf := make([]byte, 64*1024)
	for !r.stopped() {
		f, err := os.Open(pathOut(gen))
		if err != nil {
			r.sleep(50 * time.Millisecond)
			continue
		}
		f.Seek(off, io.SeekStart)
		rotated := false
		for {
			n, err := f.Read(buf)
			if n > 0 {
				off += int64(n)
				partial = append(partial, buf[:n]...)
				for {
					i := bytes.IndexByte(partial, '\n')
					if i < 0 {
						break
					}
					line := bytes.TrimRight(partial[:i], "\r")
					partial = partial[i+1:]
					if len(line) == 0 {
						continue
					}
					rot, consumed := handleLocal(line, &gen)
					if rot {
						rotated = true
						break
					}
					if !consumed {
						statFromLua.Add(1)
						send(append([]byte(nil), line...))
					}
				}
			}
			if rotated || err != nil || n == 0 {
				break
			}
		}
		f.Close()
		if rotated {
			old := pathOut(gen - 1)
			os.Remove(old)
			off, partial = 0, nil
			continue
		}
		r.sleep(15 * time.Millisecond)
	}
}

// handleLocal looks at the control lines meant for the bridge itself. It reports whether the line
// was a rotation (the outbox moves to the next file) and whether the bridge consumed it (it is not
// sent on to the other players).
func handleLocal(line []byte, gen *int) (rotated, consumed bool) {
	if !bytes.Contains(line, []byte(`"t":"`)) {
		return false, false
	}
	var m struct {
		T          string
		Gen        int
		Route      *string `json:"route"`
		AllowRelay *bool   `json:"allow_relay"`
		MaxPlayers *int    `json:"max_players"`
		Accepting  *bool   `json:"accepting"`
		Lobby      string  `json:"lobby"`
	}
	if json.Unmarshal(line, &m) != nil {
		return false, false
	}
	switch m.T {
	case "hb":
	case "rotate":
		if m.Gen > *gen {
			*gen = m.Gen
			return true, true
		}
	case "quit":
		stopRun("mod asked the bridge to quit")
	case "net_set": // the player changed the connection route, or the host a lobby setting
		setNet(m.Route, m.AllowRelay, m.MaxPlayers, m.Accepting)
		return false, true
	case "net_join": // the player wants to join a game (lobby: a relay lobby id; "": any open game)
		pushCommand(command{join: true, lobby: m.Lobby})
		return false, true
	case "net_leave": // the player leaves the game they joined (and hosts their own again)
		pushCommand(command{leave: true})
		return false, true
	}
	return false, false
}

func watchdog(r *run, dir, sess string) {
	for r.sleep(2 * time.Second) {
		b, err := os.ReadFile(filepath.Join(dir, "session.txt"))
		if err == nil && strings.TrimSpace(string(b)) != sess {
			stopRun("session changed")
			return
		}
	}
}

// main is required by -buildmode=c-shared and never runs: the game loads the DLL.
func main() {}

// start begins a run of the bridge for one game session and returns at once. A run already
// going (the DLL after a mod reload) is stopped first.
func start(dir, sess, cfgPath string) (*run, error) {
	runMu.Lock()
	if cur != nil {
		cur.end()
	}
	r := &run{stop: make(chan struct{})}
	cur = r
	runMu.Unlock()

	inMu.Lock()
	if inF != nil {
		inF.Close()
	}
	dirMu.Lock()
	ipcDir, session = dir, sess
	dirMu.Unlock()
	inGen, inF, inLen = 1, nil, 0
	inMu.Unlock()

	lf, err := os.OpenFile(filepath.Join(dir, "bridge.log"), os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0o644)
	if err == nil {
		log.SetOutput(lf)
	}
	log.Printf("LibrarianMP bridge %s session %s", NetVersion, session)

	var cfg config
	raw, err := os.ReadFile(cfgPath)
	if err == nil {
		err = json.Unmarshal(raw, &cfg)
	}
	if len(cfg.Servers) == 0 && cfg.Server != "" {
		cfg.Servers = []endpoint{{Server: cfg.Server, TLS: cfg.TLS}}
	}
	if err != nil {
		status("error", "config.json is missing or unreadable")
		r.end()
		return r, fmt.Errorf("config: %v", err)
	}
	if cfg.Room == "" {
		cfg.Room = "default"
	}
	if cfg.Mode == "" {
		cfg.Mode = "both"
	}

	go watchdog(r, dir, sess)

	sendCh := make(chan []byte, 4096)
	go tailOut(r, func(line []byte) {
		select {
		case sendCh <- line:
		default: // network unreachable and queue full: drop (poses are refreshed anyway)
		}
	})

	// Steam and the relay together, or the relay alone ("mode": "relay", dev_mode only).
	cfg.modVer = modVersion() // read here: ipcDir changes when the mod starts a new session
	setNetInit(cfg.Route, cfg.AllowRelay == nil || *cfg.AllowRelay, cfg.MaxPlayers)
	go runRoom(r, cfg, sendCh)
	return r, nil
}

// modVersion is the mod's version, which the mod writes to ipc/mod_version.txt before it starts the
// bridge (the relay lists it). Empty when the file is missing.
func modVersion() string {
	b, err := os.ReadFile(filepath.Join(curDir(), "mod_version.txt"))
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(b))
}

// dial connects to one endpoint, retrying over IPv4 only when the first try fails (some
// firewalls and networks refuse IPv6 with "access permissions" errors).
func dial(ep endpoint) (net.Conn, error) {
	d := net.Dialer{Timeout: 8 * time.Second, KeepAlive: 15 * time.Second}
	host := ep.Server
	if h, _, e := net.SplitHostPort(ep.Server); e == nil {
		host = h
	}
	try := func(network string) (net.Conn, error) {
		if ep.TLS {
			return tls.DialWithDialer(&d, network, ep.Server, &tls.Config{ServerName: host})
		}
		return d.Dial(network, ep.Server)
	}
	c, err := try("tcp")
	if err == nil {
		return c, nil
	}
	if c4, err4 := try("tcp4"); err4 == nil {
		return c4, nil
	} else {
		return nil, fmt.Errorf("%v; IPv4: %v", err, err4)
	}
}
