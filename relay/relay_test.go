package main

import (
	"bufio"
	"encoding/json"
	"net"
	"net/http"
	"testing"
	"time"
)

type tc struct {
	t    *testing.T
	conn net.Conn
	sc   *bufio.Scanner
}

func testServer(t *testing.T, edit func(*config)) (*server, string) {
	t.Helper()
	cfg := defaultConfig()
	cfg.Pass = "pw"
	cfg.FailDelay = 0
	cfg.BeatEvery = 100 * time.Millisecond
	cfg.JoinWait = 300 * time.Millisecond
	cfg.StatusPage = true
	if edit != nil {
		edit(&cfg)
	}
	s := newServer(cfg)
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { ln.Close() })
	go s.serve(ln)
	return s, ln.Addr().String()
}

func dialHello(t *testing.T, addr string, hello map[string]any) *tc {
	t.Helper()
	conn, err := net.Dial("tcp", addr)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { conn.Close() })
	c := &tc{t: t, conn: conn, sc: bufio.NewScanner(conn)}
	c.send(hello)
	return c
}

func hello(name, net_ string) map[string]any {
	return map[string]any{"t": "hello", "proto": 2, "pass": "pw", "name": name, "ver": "0.3.46", "net": net_, "build": "100", "steam": "S" + name}
}

func (c *tc) send(m map[string]any) {
	c.t.Helper()
	b, _ := json.Marshal(m)
	c.conn.Write(append(b, '\n'))
}

// next reads the next line, skipping nothing.
func (c *tc) next() map[string]any {
	c.t.Helper()
	c.conn.SetReadDeadline(time.Now().Add(3 * time.Second))
	if !c.sc.Scan() {
		c.t.Fatalf("connection ended: %v", c.sc.Err())
	}
	var m map[string]any
	if err := json.Unmarshal(c.sc.Bytes(), &m); err != nil {
		c.t.Fatal(err)
	}
	return m
}

// expect reads lines until one of type t arrives.
func (c *tc) expect(typ string) map[string]any {
	c.t.Helper()
	for i := 0; i < 20; i++ {
		m := c.next()
		if m["t"] == typ {
			return m
		}
	}
	c.t.Fatalf("no %q message arrived", typ)
	return nil
}

func (c *tc) closed() bool {
	c.conn.SetReadDeadline(time.Now().Add(2 * time.Second))
	for c.sc.Scan() {
	}
	return c.sc.Err() == nil // EOF, not a timeout
}

func connect(t *testing.T, addr, name string) *tc {
	c := dialHello(t, addr, hello(name, "0.7.0"))
	if m := c.next(); m["t"] != "welcome" {
		t.Fatalf("want welcome, got %v", m)
	}
	return c
}

func openLobby(t *testing.T, h *tc, name string, max int) string {
	h.send(map[string]any{"t": "lobby_open", "name": name, "max": max})
	return h.expect("lobby_opened")["lobby"].(string)
}

func TestVersionAndPasswordChecks(t *testing.T) {
	_, addr := testServer(t, func(c *config) { c.AuthLimit = 3 })

	c := dialHello(t, addr, map[string]any{"t": "hello", "proto": 1, "pass": "pw", "name": "A", "net": "0.7.0"})
	if m := c.next(); m["code"] != "relay_version" {
		t.Fatalf("old proto: %v", m)
	}
	c = dialHello(t, addr, map[string]any{"t": "hello", "proto": 2, "pass": "pw", "name": "A"})
	if m := c.next(); m["code"] != "bad_hello" {
		t.Fatalf("missing net: %v", m)
	}
	for i := 0; i < 3; i++ {
		c = dialHello(t, addr, map[string]any{"t": "hello", "proto": 2, "pass": "nope", "name": "A", "net": "0.7.0"})
		if m := c.next(); m["code"] != "wrong_password" {
			t.Fatalf("bad password: %v", m)
		}
	}
	// Locked out now, even with the right password.
	c = dialHello(t, addr, hello("A", "0.7.0"))
	if m := c.next(); m["code"] != "rate_limited" {
		t.Fatalf("rate limit: %v", m)
	}
}

func TestLobbyListAndHeartbeat(t *testing.T) {
	_, addr := testServer(t, nil)
	host := connect(t, addr, "Host")
	id := openLobby(t, host, "Ann's Library", 4)

	b := connect(t, addr, "B")
	b.send(map[string]any{"t": "list", "sub": true})
	l := b.expect("lobbies")["lobbies"].([]any)
	if len(l) != 1 {
		t.Fatalf("want 1 lobby, got %v", l)
	}
	e := l[0].(map[string]any)
	if e["id"] != id || e["name"] != "Ann's Library" || e["players"].(float64) != 1 || e["max"].(float64) != 4 ||
		e["compatible"] != true || e["full"] != false {
		t.Fatalf("lobby entry: %v", e)
	}

	// A player-count change reaches subscribers right away.
	host.send(map[string]any{"t": "lobby_update", "players": 4})
	e = b.expect("lobbies")["lobbies"].([]any)[0].(map[string]any)
	if e["full"] != true {
		t.Fatalf("lobby should be full: %v", e)
	}
	// Not accepting: unlisted.
	host.send(map[string]any{"t": "lobby_update", "accepting": false})
	if l := b.expect("lobbies")["lobbies"].([]any); len(l) != 0 {
		t.Fatalf("closed lobby still listed: %v", l)
	}
	host.send(map[string]any{"t": "lobby_update", "accepting": true, "players": 1})
	b.expect("lobbies")

	// Beats keep it alive past three intervals; silence drops it.
	for i := 0; i < 6; i++ {
		time.Sleep(60 * time.Millisecond)
		host.send(map[string]any{"t": "lobby_beat"})
	}
	b.send(map[string]any{"t": "list", "sub": true})
	if l := b.expect("lobbies")["lobbies"].([]any); len(l) != 1 {
		t.Fatal("lobby dropped despite heartbeats")
	}
	m := host.expect("lobby_closed")
	if m["reason"] != "timeout" {
		t.Fatalf("heartbeat timeout: %v", m)
	}
	if l := b.expect("lobbies")["lobbies"].([]any); len(l) != 0 {
		t.Fatalf("timed out lobby still listed: %v", l)
	}
}

func TestLobbyClosedWhenHostLeaves(t *testing.T) {
	_, addr := testServer(t, nil)
	host := connect(t, addr, "Host")
	openLobby(t, host, "L", 4)
	b := connect(t, addr, "B")
	b.send(map[string]any{"t": "list", "sub": true})
	b.expect("lobbies")
	host.conn.Close()
	if l := b.expect("lobbies")["lobbies"].([]any); len(l) != 0 {
		t.Fatalf("lobby outlived its host: %v", l)
	}
}

func TestIncompatibleAndMax(t *testing.T) {
	_, addr := testServer(t, func(c *config) { c.MaxPlayers = 6 })
	host := connect(t, addr, "Host")
	host.send(map[string]any{"t": "lobby_open", "name": "L", "max": 50})
	if m := host.expect("lobby_opened"); m["max"].(float64) != 6 {
		t.Fatalf("max not clamped to the relay's cap: %v", m)
	}
	old := dialHello(t, addr, hello("Old", "0.6.0"))
	old.expect("welcome")
	old.send(map[string]any{"t": "list"})
	e := old.expect("lobbies")["lobbies"].([]any)[0].(map[string]any)
	if e["compatible"] != false || e["reason"] != "net_version" {
		t.Fatalf("incompatible flag: %v", e)
	}
	old.send(map[string]any{"t": "join_req", "lobby": e["id"]})
	if m := old.expect("join_result"); m["ok"] != false || m["reason"] != "update_required" {
		t.Fatalf("join across versions: %v", m)
	}
}

func TestJoinBrokeringAndForwarding(t *testing.T) {
	_, addr := testServer(t, nil)
	host := connect(t, addr, "Host")
	id := openLobby(t, host, "L", 4)

	a := connect(t, addr, "A")
	a.send(map[string]any{"t": "join_req", "lobby": id, "pass": "secret", "steam": "7656", "name": "Ann"})
	ask := host.expect("join_ask")
	if ask["pass"] != "secret" || ask["steam"] != "7656" || ask["name"] != "Ann" {
		t.Fatalf("join_ask: %v", ask)
	}
	host.send(map[string]any{"t": "join_ans", "req": ask["req"], "ok": true})
	res := a.expect("join_result")
	peerMsg := host.expect("join_peer")
	if res["ok"] != true || res["host_steam"] != "SHost" || res["token"] == "" || res["token"] != peerMsg["token"] ||
		peerMsg["steam"] != "7656" || peerMsg["id"] != ask["id"] || res["forward"] != true {
		t.Fatalf("brokered join: %v / %v", res, peerMsg)
	}

	// The star: host <-> member, nothing else.
	a.send(map[string]any{"t": "tun", "d": map[string]any{"x": 1}})
	got := host.expect("tun")
	if got["from"] != ask["id"] || got["d"].(map[string]any)["x"].(float64) != 1 {
		t.Fatalf("member -> host: %v", got)
	}
	host.send(map[string]any{"t": "tun", "to": ask["id"], "d": "hi"})
	if got := a.expect("tun"); got["d"] != "hi" {
		t.Fatalf("host -> member: %v", got)
	}

	// Only the host can kick.
	a.send(map[string]any{"t": "kick", "id": ask["id"]})
	if m := a.expect("error"); m["code"] != "not_host" {
		t.Fatalf("member kick: %v", m)
	}
	host.send(map[string]any{"t": "kick", "id": ask["id"]})
	if m := a.expect("lobby_closed"); m["reason"] != "kicked" {
		t.Fatalf("kick: %v", m)
	}
	if m := host.expect("member_left"); m["reason"] != "kicked" {
		t.Fatalf("host told of kick: %v", m)
	}
	a.send(map[string]any{"t": "tun", "d": 1}) // no longer a member: goes nowhere
	a.send(map[string]any{"t": "ping"})
	a.expect("pong")
}

func TestJoinRefusalsAndTimeout(t *testing.T) {
	_, addr := testServer(t, func(c *config) { c.BeatEvery = 5 * time.Second })
	host := connect(t, addr, "Host")
	id := openLobby(t, host, "L", 2)
	a := connect(t, addr, "A")

	a.send(map[string]any{"t": "join_req", "lobby": "nope"})
	if m := a.expect("join_result"); m["reason"] != "gone" {
		t.Fatalf("unknown lobby: %v", m)
	}
	// The host refuses.
	for _, why := range []string{"banned", "password", "full", "weird"} {
		a.send(map[string]any{"t": "join_req", "lobby": id})
		ask := host.expect("join_ask")
		host.send(map[string]any{"t": "join_ans", "req": ask["req"], "ok": false, "reason": why})
		want := why
		if why == "weird" {
			want = "refused"
		}
		if m := a.expect("join_result"); m["ok"] != false || m["reason"] != want {
			t.Fatalf("refusal %s: %v", why, m)
		}
	}
	// A full lobby is refused by the relay without bothering the host.
	host.send(map[string]any{"t": "lobby_update", "players": 2})
	host.send(map[string]any{"t": "ping"})
	host.expect("pong") // the update has been handled
	a.send(map[string]any{"t": "join_req", "lobby": id})
	if m := a.expect("join_result"); m["reason"] != "full" {
		t.Fatalf("full lobby: %v", m)
	}
	host.send(map[string]any{"t": "lobby_update", "players": 1})
	host.send(map[string]any{"t": "ping"})
	host.expect("pong")
	// A host that never answers.
	a.send(map[string]any{"t": "join_req", "lobby": id})
	host.expect("join_ask")
	if m := a.expect("join_result"); m["reason"] != "timeout" {
		t.Fatalf("host silent: %v", m)
	}
	// Answers for requests that aren't the host's own are ignored.
	other := connect(t, addr, "Other")
	oid := openLobby(t, other, "L2", 4)
	a.send(map[string]any{"t": "join_req", "lobby": oid})
	ask := other.expect("join_ask")
	host.send(map[string]any{"t": "join_ans", "req": ask["req"], "ok": true})
	other.send(map[string]any{"t": "join_ans", "req": ask["req"], "ok": true})
	if m := a.expect("join_result"); m["ok"] != true || m["lobby"] != oid {
		t.Fatalf("answer from the wrong host accepted: %v", m)
	}
}

func TestMemberLeavesAndLobbyLimit(t *testing.T) {
	_, addr := testServer(t, func(c *config) { c.MaxLobbies = 1 })
	host := connect(t, addr, "Host")
	id := openLobby(t, host, "L", 4)
	h2 := connect(t, addr, "H2")
	h2.send(map[string]any{"t": "lobby_open", "name": "L2"})
	if m := h2.expect("error"); m["code"] != "relay_full" {
		t.Fatalf("lobby limit: %v", m)
	}
	a := connect(t, addr, "A")
	a.send(map[string]any{"t": "join_req", "lobby": id})
	ask := host.expect("join_ask")
	host.send(map[string]any{"t": "join_ans", "req": ask["req"], "ok": true})
	a.expect("join_result")
	a.conn.Close()
	if m := host.expect("member_left"); m["id"] != ask["id"] {
		t.Fatalf("member left: %v", m)
	}
}

func TestMatchmakingOnlyRelay(t *testing.T) {
	_, addr := testServer(t, func(c *config) { c.Forward = false })
	host := connect(t, addr, "Host")
	id := openLobby(t, host, "L", 4)
	a := connect(t, addr, "A")
	a.send(map[string]any{"t": "join_req", "lobby": id})
	ask := host.expect("join_ask")
	host.send(map[string]any{"t": "join_ans", "req": ask["req"], "ok": true})
	if m := a.expect("join_result"); m["forward"] != false {
		t.Fatalf("forward flag: %v", m)
	}
	a.send(map[string]any{"t": "tun", "d": 1})
	if m := a.expect("error"); m["code"] != "forward_off" {
		t.Fatalf("tun on a matchmaking-only relay: %v", m)
	}
}

func TestLegacyRoomsStillWork(t *testing.T) {
	_, addr := testServer(t, nil)
	mk := func(name string) *tc {
		c := dialHello(t, addr, map[string]any{"t": "hello", "room": "r", "pass": "pw", "name": name, "ver": "0.7.0"})
		if m := c.next(); m["t"] != "welcome" {
			t.Fatalf("legacy welcome: %v", m)
		}
		return c
	}
	a := mk("A")
	b := mk("B")
	a.expect("join")
	a.send(map[string]any{"t": "pose", "key": "k", "own": true, "x": 1})
	if m := b.expect("pose"); m["from"] == nil {
		t.Fatalf("legacy forward: %v", m)
	}
	c := mk("C") // replays remembered state
	if m := c.expect("pose"); m["key"] != "k" {
		t.Fatalf("legacy replay: %v", m)
	}
	bad := dialHello(t, addr, map[string]any{"t": "hello", "room": "r", "pass": "bad", "name": "X"})
	if m := bad.next(); m["msg"] != "wrong password" {
		t.Fatalf("legacy bad password: %v", m)
	}
}

func TestHealth(t *testing.T) {
	s, _ := testServer(t, nil)
	h := http.NewServeMux()
	h.Handle("/", s.healthHandler())
	srv := &http.Server{Handler: h}
	ln, _ := net.Listen("tcp", "127.0.0.1:0")
	go srv.Serve(ln)
	t.Cleanup(func() { srv.Close() })
	if err := healthcheck(ln.Addr().String()); err != nil {
		t.Fatal(err)
	}
	resp, err := http.Get("http://" + ln.Addr().String() + "/status")
	if err != nil || resp.StatusCode != 200 {
		t.Fatalf("status page: %v %v", err, resp)
	}
	var st map[string]any
	json.NewDecoder(resp.Body).Decode(&st)
	if st["version"] != Version || st["lobbies"].(float64) != 0 {
		t.Fatalf("status: %v", st)
	}
	s.cfg.StatusPage = false
	off := s.healthHandler()
	rec := &respRecorder{}
	off.ServeHTTP(rec, mustReq("/status"))
	if rec.code != 404 {
		t.Fatalf("/status should be off by default, got %d", rec.code)
	}
}

type respRecorder struct {
	code int
	h    http.Header
}

func (r *respRecorder) Header() http.Header {
	if r.h == nil {
		r.h = http.Header{}
	}
	return r.h
}
func (r *respRecorder) Write(b []byte) (int, error) { return len(b), nil }
func (r *respRecorder) WriteHeader(c int)           { r.code = c }

func mustReq(path string) *http.Request {
	r, _ := http.NewRequest("GET", path, nil)
	return r
}
