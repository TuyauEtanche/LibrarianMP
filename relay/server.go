package main

import (
	"bufio"
	"crypto/subtle"
	"encoding/json"
	"fmt"
	"log"
	"net"
	"net/http"
	"strings"
	"sync"
	"time"
)

const (
	// Version is the relay's own version; RelayProto is the coordinator protocol it speaks. A
	// client whose hello names another proto is refused with code "relay_version".
	Version    = "0.6.0"
	RelayProto = 4
)

type config struct {
	Addr, Pass, Cert, Key string
	Name, MOTD            string
	MaxLobbies            int
	MaxPlayers            int
	AuthLimit             int // failed password attempts per IP per minute (0 = no limit)
	HealthAddr            string
	StatusPage            bool
	LogLevel              string

	MaxMsg      int           // longest line accepted
	SendBuffer  int           // queued messages per client
	IdleTimeout time.Duration // a connection silent this long is dropped (clients ping every 20 s)
	BeatEvery   time.Duration // a lobby host's heartbeat interval; 3 missed drops the lobby
	JoinWait    time.Duration // how long the host has to answer a join request
	FailDelay   time.Duration // pause after a wrong password
}

func defaultConfig() config {
	return config{
		Addr: ":7777", Name: "LibrarianMP Relay", MaxLobbies: 20, MaxPlayers: SafetyCeiling,
		AuthLimit: 5, HealthAddr: ":8080", LogLevel: "info",
		MaxMsg: 64 * 1024, SendBuffer: 2048, IdleTimeout: 60 * time.Second,
		BeatEvery: 10 * time.Second, JoinWait: 10 * time.Second, FailDelay: time.Second,
	}
}

type server struct {
	cfg config

	mu     sync.Mutex // guards nextID and all coordinator state
	nextID int

	peers   map[int]*peer
	lobbies map[string]*lobby
	pending map[int]*pendingJoin
	nextReq int

	failMu sync.Mutex
	fails  map[string][]time.Time

	codes     map[string]*lobby      // open lobbies by room code (guarded by mu)
	codeFails map[string][]time.Time // wrong room codes per IP in the last minute (guarded by mu)
}

func newServer(cfg config) *server {
	return &server{
		cfg: cfg, peers: map[int]*peer{},
		lobbies: map[string]*lobby{}, pending: map[int]*pendingJoin{}, fails: map[string][]time.Time{},
		codes: map[string]*lobby{}, codeFails: map[string][]time.Time{},
	}
}

func (s *server) logf(format string, a ...any) { log.Printf(format, a...) }

func (s *server) debugf(format string, a ...any) {
	if s.cfg.LogLevel == "debug" {
		log.Printf(format, a...)
	}
}

type helloMsg struct {
	T     string
	Proto int
	Room  string
	Pass  string
	Name  string
	Ver   string // mod version
	Net   string // bridge (net protocol) version
	Build string // game build id
	PID   string // the player's id for this run (coord.go)
}

func hostOf(a net.Addr) string {
	h, _, err := net.SplitHostPort(a.String())
	if err != nil {
		return a.String()
	}
	return h
}

func refuse(conn net.Conn, code, msg string, extra map[string]any) {
	m := map[string]any{"t": "error", "code": code, "msg": msg}
	for k, v := range extra {
		m[k] = v
	}
	conn.SetWriteDeadline(time.Now().Add(5 * time.Second))
	conn.Write(mustJSON(m))
}

// authenticate checks the relay password. It returns "" when the client may go on, else the
// error code. A client that fails AuthLimit times in a minute is refused outright for the rest
// of that minute, even with the right password.
func (s *server) authenticate(ip, pass string) string {
	if s.cfg.Pass == "" {
		return ""
	}
	now := time.Now()
	s.failMu.Lock()
	recent := s.fails[ip][:0]
	for _, t := range s.fails[ip] {
		if now.Sub(t) < time.Minute {
			recent = append(recent, t)
		}
	}
	if len(recent) == 0 {
		delete(s.fails, ip)
	} else {
		s.fails[ip] = recent
	}
	if s.cfg.AuthLimit > 0 && len(recent) >= s.cfg.AuthLimit {
		s.failMu.Unlock()
		return "rate_limited"
	}
	s.failMu.Unlock()
	if subtle.ConstantTimeCompare([]byte(pass), []byte(s.cfg.Pass)) == 1 {
		return ""
	}
	s.failMu.Lock()
	s.fails[ip] = append(s.fails[ip], now)
	s.failMu.Unlock()
	time.Sleep(s.cfg.FailDelay)
	return "wrong_password"
}

func clip(s string, n int) string {
	if len(s) > n {
		return s[:n]
	}
	return s
}

func (s *server) handle(conn net.Conn) {
	defer conn.Close()
	remote := conn.RemoteAddr().String()
	ip := hostOf(conn.RemoteAddr())
	sc := bufio.NewScanner(conn)
	sc.Buffer(make([]byte, 4096), s.cfg.MaxMsg)

	conn.SetReadDeadline(time.Now().Add(15 * time.Second))
	if !sc.Scan() {
		return
	}
	var h helloMsg
	if err := json.Unmarshal(sc.Bytes(), &h); err != nil || h.T != "hello" {
		refuse(conn, "bad_hello", "expected hello", nil)
		return
	}
	if h.Proto != RelayProto { // a bridge from before the lobby protocol sends none
		if h.Proto == 0 {
			s.logf("%s: refused a bridge that speaks the old room protocol", ip)
		}
		refuse(conn, "relay_version", fmt.Sprintf("this relay speaks protocol %d, not %d", RelayProto, h.Proto),
			map[string]any{"relay": Version, "relay_proto": RelayProto})
		return
	}
	switch s.authenticate(ip, h.Pass) {
	case "wrong_password":
		s.logf("%s: bad password", ip)
		refuse(conn, "wrong_password", "wrong password", nil)
		return
	case "rate_limited":
		s.logf("%s: too many bad passwords", ip)
		refuse(conn, "rate_limited", "too many wrong passwords, try again in a minute", nil)
		return
	}
	h.Name = clip(h.Name, 32)
	if h.Name == "" {
		h.Name = "Librarian"
	}
	if h.Net == "" {
		refuse(conn, "bad_hello", "hello needs the bridge version (net)", nil)
		return
	}
	s.handlePeer(conn, sc, h, remote)
}

// --- health -----------------------------------------------------------------------------------

func (s *server) healthHandler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("/healthz", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/plain")
		fmt.Fprintln(w, "ok")
	})
	if s.cfg.StatusPage {
		mux.HandleFunc("/status", func(w http.ResponseWriter, r *http.Request) {
			s.mu.Lock()
			players := len(s.peers)
			lobbies := len(s.lobbies)
			s.mu.Unlock()
			w.Header().Set("Content-Type", "application/json")
			json.NewEncoder(w).Encode(map[string]any{
				"relay": s.cfg.Name, "version": Version, "proto": RelayProto,
				"lobbies": lobbies, "players": players,
			})
		})
	}
	return mux
}

// healthcheck is what `relay -healthcheck` runs inside the container (the image has no curl).
func healthcheck(addr string) error {
	host, port, err := net.SplitHostPort(addr)
	if err != nil {
		return err
	}
	if host == "" || host == "0.0.0.0" || host == "::" {
		host = "127.0.0.1"
	}
	c := http.Client{Timeout: 3 * time.Second}
	resp, err := c.Get("http://" + net.JoinHostPort(host, port) + "/healthz")
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return fmt.Errorf("healthz: %s", strings.TrimSpace(resp.Status))
	}
	return nil
}

func (s *server) serve(ln net.Listener) {
	go s.reap()
	for {
		conn, err := ln.Accept()
		if err != nil {
			if strings.Contains(err.Error(), "closed") {
				return
			}
			log.Print(err)
			time.Sleep(100 * time.Millisecond)
			continue
		}
		if tc, ok := conn.(*net.TCPConn); ok {
			tc.SetNoDelay(true)
			tc.SetKeepAlive(true)
		}
		go s.handle(conn)
	}
}
