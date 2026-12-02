// LibrarianMP bridge: runs next to the game and connects the UE4SS Lua mod to the relay.
//
// UE4SS Lua has no sockets, so the mod and the bridge talk through files in the ipc folder:
//
//	out.<gen>.jsonl  Lua appends one JSON message per line; the bridge tails it and sends to the relay.
//	in.<gen>.jsonl   the bridge appends what the relay sends; Lua tails it.
//	session.txt      written by Lua before it starts the bridge. A bridge whose session no longer
//	                 matches exits, so a game restart never leaves two bridges running.
//
// When a file passes ~1 MB the writer appends {"t":"rotate","gen":N+1} and continues in the next
// generation; the reader follows and deletes the old file. The bridge exits when the game process
// is gone (closed or crashed) or a newer session replaced it.
//
// Usage: LibrarianMP-Bridge.exe <ipc-dir> <session-id> <config.json>
//
// The same code also builds as LibrarianMP-Net-<NetVersion>.dll (build tag "dll", see dll.go): a
// Lua C module the mod loads into the game process, which avoids starting an unsigned exe. In
// that mode nothing may call os.Exit (it would close the game): stopRun ends the run instead.
package main

import (
	"bufio"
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
	"time"
)

const (
	Version     = "0.3.10" // the exe (main.lua BRIDGE_VERSION)
	NetVersion  = "0.3.0"  // the DLL (main.lua NET_VERSION)
	rotateBytes = 1 << 20
)

type endpoint struct {
	Server string `json:"server"` // host:port
	TLS    bool   `json:"tls"`
}

type config struct {
	Mode       string     `json:"mode"`        // "both" (default: Steam and relay at once), "steam" (relay as fallback) or "relay"
	SteamHost  string     `json:"steam_host"`  // "auto" (default), "host" or "join"
	SteamAppID uint32     `json:"steam_appid"` // 0 = detect
	Server     string     `json:"server"`      // host:port (used when servers is empty)
	TLS        bool       `json:"tls"`
	Servers    []endpoint `json:"servers"` // tried in order, e.g. LAN first, then Funnel
	Password   string     `json:"password"`
	Room       string     `json:"room"`
	Name       string     `json:"name"`
	HostAfter  float64    `json:"host_after"` // seconds to look for a session before hosting (0 = 6-9 s)
}

var (
	ipcDir  string
	session string

	inMu  sync.Mutex
	inGen = 1
	inF   *os.File
	inLen int64

	// inProcess is true when running inside the game as the DLL.
	inProcess bool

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

// stopRun ends the current run: the exe exits, the DLL stops its goroutines and stays loaded.
func stopRun(why string) {
	log.Printf("stopping: %s", why)
	if !inProcess {
		os.Exit(0)
	}
	runMu.Lock()
	r := cur
	runMu.Unlock()
	if r != nil {
		r.end()
	}
}

// ver is the version this build reports to the mod and the other players.
func ver() string {
	if inProcess {
		return NetVersion
	}
	return Version
}

func pathIn(g int) string  { return filepath.Join(ipcDir, fmt.Sprintf("in.%d.jsonl", g)) }
func pathOut(g int) string { return filepath.Join(ipcDir, fmt.Sprintf("out.%d.jsonl", g)) }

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
	if inLen > rotateBytes {
		inGen++
		inF.Write([]byte(fmt.Sprintf("{\"t\":\"rotate\",\"gen\":%d}\n", inGen)))
		inF.Close()
		inF = nil
		inLen = 0
	}
}

func status(state, msg string) {
	b, _ := json.Marshal(map[string]any{"t": "net", "state": state, "msg": msg, "bridge": ver()})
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
					if handleLocal(line, &gen) {
						rotated = true
						break
					}
					send(append([]byte(nil), line...))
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

// handleLocal consumes control lines meant for the bridge itself. Returns true on rotation.
func handleLocal(line []byte, gen *int) bool {
	if !bytes.Contains(line, []byte(`"t":"`)) {
		return false
	}
	var m struct {
		T   string
		Gen int
	}
	if json.Unmarshal(line, &m) != nil {
		return false
	}
	switch m.T {
	case "hb":
		return false
	case "rotate":
		if m.Gen > *gen {
			*gen = m.Gen
			return true
		}
	case "quit":
		stopRun("mod asked the bridge to quit")
	}
	return false
}

func watchdog(r *run, dir, sess string) {
	for r.sleep(2 * time.Second) {
		b, err := os.ReadFile(filepath.Join(dir, "session.txt"))
		if err == nil && strings.TrimSpace(string(b)) != sess {
			stopRun("session changed")
			return
		}
		if !inProcess && !gameRunning() {
			stopRun("game is no longer running")
			return
		}
	}
}

func main() {
	if len(os.Args) < 4 {
		fmt.Println("LibrarianMP bridge " + Version + " - started by the LibrarianMP mod, not by hand.")
		os.Exit(2)
	}
	r, err := start(os.Args[1], os.Args[2], os.Args[3])
	if err != nil {
		log.Fatalf("%v", err)
	}
	<-r.stop
}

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
	ipcDir, session = dir, sess
	inGen, inF, inLen = 1, nil, 0
	inMu.Unlock()

	lf, err := os.OpenFile(filepath.Join(ipcDir, "bridge.log"), os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0o644)
	if err == nil {
		log.SetOutput(lf)
	}
	kind := "exe"
	if inProcess {
		kind = "dll"
	}
	log.Printf("LibrarianMP bridge %s (%s) session %s", ver(), kind, session)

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

	go func() {
		// Steam and the relay together, and Steam inside the game: runRoom. The exe's Steam mode
		// keeps its own loop (runSteam), unchanged since exe 0.3.10.
		if cfg.Mode == "both" || (cfg.Mode == "steam" && inProcess) {
			runRoom(r, cfg, sendCh)
			return
		}
		if cfg.Mode == "steam" {
			err := runSteam(r, cfg, sendCh) // returns if Steam cannot be used or the run ends
			if r.stopped() {
				return
			}
			log.Printf("steam unavailable: %v", err)
			if len(cfg.Servers) == 0 {
				status("error", "Steam is unavailable ("+err.Error()+") and no relay server is set")
				return
			}
			status("fallback", "Steam unavailable ("+err.Error()+"), using the relay server")
		}
		if len(cfg.Servers) == 0 {
			status("error", "config.json has no relay server")
			return
		}
		runRelay(r, cfg, sendCh)
	}()
	return r, nil
}

// runRelay connects to the relay server(s) in cfg until the run ends.
func runRelay(r *run, cfg config, sendCh chan []byte) {
	if strings.TrimSpace(cfg.Name) == "" {
		cfg.Name = os.Getenv("USERNAME") // Windows account name when no name is set
	}
	var connMu sync.Mutex
	var conn net.Conn

	// Writer: drains sendCh to the current connection.
	go func() {
		for {
			var line []byte
			select {
			case <-r.stop:
				connMu.Lock()
				if conn != nil {
					conn.Close() // ends the reader below
				}
				connMu.Unlock()
				return
			case line = <-sendCh:
			}
			connMu.Lock()
			c := conn
			connMu.Unlock()
			if c == nil {
				continue
			}
			c.SetWriteDeadline(time.Now().Add(5 * time.Second))
			if _, err := c.Write(append(line, '\n')); err != nil {
				c.Close()
			}
		}
	}()

	backoff := time.Second
	for !r.stopped() {
		var c net.Conn
		var errs []string
		for _, ep := range cfg.Servers {
			status("connecting", ep.Server)
			cc, err := dial(ep)
			if err == nil {
				c = cc
				log.Printf("connected to %s (tls=%v)", ep.Server, ep.TLS)
				break
			}
			log.Printf("dial %s: %v", ep.Server, err)
			errs = append(errs, ep.Server+": "+err.Error())
		}
		if c == nil {
			status("disconnected", strings.Join(errs, " | "))
			r.sleep(backoff)
			if backoff < 15*time.Second {
				backoff *= 2
			}
			continue
		}
		if tc, ok := c.(*net.TCPConn); ok {
			tc.SetNoDelay(true)
		}
		hello, _ := json.Marshal(map[string]any{"t": "hello", "room": cfg.Room, "pass": cfg.Password, "name": cfg.Name, "ver": ver()})
		c.Write(append(hello, '\n'))
		connMu.Lock()
		conn = c
		connMu.Unlock()
		if r.stopped() { // the writer may have missed this connection
			c.Close()
		}

		stopPing := make(chan struct{})
		go func() {
			t := time.NewTicker(20 * time.Second)
			defer t.Stop()
			for {
				select {
				case <-t.C:
					select {
					case sendCh <- []byte(`{"t":"ping"}`):
					default:
					}
				case <-stopPing:
					return
				}
			}
		}()

		sc := bufio.NewScanner(c)
		sc.Buffer(make([]byte, 4096), 256*1024)
		welcomed := false
		for {
			c.SetReadDeadline(time.Now().Add(70 * time.Second))
			if !sc.Scan() {
				break
			}
			line := sc.Bytes()
			if bytes.Contains(line, []byte(`"t":"pong"`)) {
				continue
			}
			if !welcomed && bytes.Contains(line, []byte(`"t":"welcome"`)) {
				welcomed = true
				backoff = time.Second
				log.Printf("joined room %s", cfg.Room)
			}
			if bytes.Contains(line, []byte(`"t":"error"`)) {
				log.Printf("relay error: %s", line)
			}
			toLua(line)
		}
		close(stopPing)
		connMu.Lock()
		conn = nil
		connMu.Unlock()
		c.Close()
		if r.stopped() {
			return
		}
		msg := "connection lost"
		if err := sc.Err(); err != nil {
			msg = err.Error()
		}
		log.Printf("disconnected: %s", msg)
		status("disconnected", msg)
		r.sleep(backoff)
		if backoff < 15*time.Second {
			backoff *= 2
		}
	}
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
