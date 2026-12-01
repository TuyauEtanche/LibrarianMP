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
	Version     = "0.3.12"
	rotateBytes = 1 << 20
)

type endpoint struct {
	Server string `json:"server"` // host:port
	TLS    bool   `json:"tls"`
}

type config struct {
	Mode       string     `json:"mode"`        // "steam" (default, relay as fallback) or "relay"
	SteamHost  string     `json:"steam_host"`  // "auto" (default), "host" or "join"
	SteamAppID uint32     `json:"steam_appid"` // 0 = detect
	Server     string     `json:"server"`      // host:port (used when servers is empty)
	TLS        bool       `json:"tls"`
	Servers    []endpoint `json:"servers"` // tried in order, e.g. LAN first, then Funnel
	Password   string     `json:"password"`
	Room       string     `json:"room"`
	Name       string     `json:"name"`
}

var (
	ipcDir  string
	session string

	inMu  sync.Mutex
	inGen = 1
	inF   *os.File
	inLen int64
)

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
	b, _ := json.Marshal(map[string]any{"t": "net", "state": state, "msg": msg, "bridge": Version})
	toLua(b)
}

// tailOut follows the mod's outbox files and hands complete lines to send.
func tailOut(send func([]byte)) {
	gen := 1
	var off int64
	var partial []byte
	buf := make([]byte, 64*1024)
	for {
		f, err := os.Open(pathOut(gen))
		if err != nil {
			time.Sleep(50 * time.Millisecond)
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
		time.Sleep(15 * time.Millisecond)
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
		log.Printf("mod asked bridge to quit")
		os.Exit(0)
	}
	return false
}

func watchdog() {
	for {
		time.Sleep(2 * time.Second)
		b, err := os.ReadFile(filepath.Join(ipcDir, "session.txt"))
		if err == nil && strings.TrimSpace(string(b)) != session {
			log.Printf("session changed, exiting")
			os.Exit(0)
		}
		if !gameRunning() {
			log.Printf("game is no longer running, exiting")
			os.Exit(0)
		}
	}
}

func main() {
	if len(os.Args) < 4 {
		fmt.Println("LibrarianMP bridge " + Version + " - started by the LibrarianMP mod, not by hand.")
		os.Exit(2)
	}
	ipcDir, session = os.Args[1], os.Args[2]
	lf, err := os.OpenFile(filepath.Join(ipcDir, "bridge.log"), os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0o644)
	if err == nil {
		log.SetOutput(lf)
	}
	log.Printf("LibrarianMP bridge %s session %s", Version, session)

	var cfg config
	raw, err := os.ReadFile(os.Args[3])
	if err == nil {
		err = json.Unmarshal(raw, &cfg)
	}
	if len(cfg.Servers) == 0 && cfg.Server != "" {
		cfg.Servers = []endpoint{{Server: cfg.Server, TLS: cfg.TLS}}
	}
	if err != nil {
		status("error", "config.json is missing or unreadable")
		log.Fatalf("config: %v", err)
	}
	if cfg.Room == "" {
		cfg.Room = "default"
	}
	if cfg.Mode == "" {
		cfg.Mode = "steam"
	}

	go watchdog()

	sendCh := make(chan []byte, 4096)
	go tailOut(func(line []byte) {
		select {
		case sendCh <- line:
		default: // network unreachable and queue full: drop (poses are refreshed anyway)
		}
	})

	if cfg.Mode == "steam" {
		err := runSteam(cfg, sendCh) // returns only if Steam cannot be used
		log.Printf("steam unavailable: %v", err)
		if len(cfg.Servers) == 0 {
			status("error", "Steam is unavailable ("+err.Error()+") and no relay server is set")
			select {}
		}
		status("fallback", "Steam unavailable ("+err.Error()+"), using the relay server")
	}
	if len(cfg.Servers) == 0 {
		status("error", "config.json has no relay server")
		select {}
	}
	runRelay(cfg, sendCh)
}

// runRelay connects to the relay server(s) in cfg and never returns.
func runRelay(cfg config, sendCh chan []byte) {
	if strings.TrimSpace(cfg.Name) == "" {
		cfg.Name = os.Getenv("USERNAME") // Windows account name when no name is set
	}
	var connMu sync.Mutex
	var conn net.Conn

	// Writer: drains sendCh to the current connection.
	go func() {
		for line := range sendCh {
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
	for {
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
			time.Sleep(backoff)
			if backoff < 15*time.Second {
				backoff *= 2
			}
			continue
		}
		if tc, ok := c.(*net.TCPConn); ok {
			tc.SetNoDelay(true)
		}
		hello, _ := json.Marshal(map[string]any{"t": "hello", "room": cfg.Room, "pass": cfg.Password, "name": cfg.Name, "ver": Version})
		c.Write(append(hello, '\n'))
		connMu.Lock()
		conn = c
		connMu.Unlock()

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
		msg := "connection lost"
		if err := sc.Err(); err != nil {
			msg = err.Error()
		}
		log.Printf("disconnected: %s", msg)
		status("disconnected", msg)
		time.Sleep(backoff)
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
