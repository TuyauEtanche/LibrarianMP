package main

// The coordinator protocol (hello with "proto":4). The relay keeps a registry of lobbies that
// hosts open, lists the ones accepting players, brokers joins and forwards game traffic between a
// lobby's host and its clients (a star around the host). It keeps no game state: the host is the
// source of truth.
//
// "pid" is the player's id, chosen by its bridge for the run (a random number): it names a player
// across relay connections, so a player can find its host's lobby again after the relay restarted.
//
// Every lobby has a room code (6 characters from codeAlphabet, shown as XXX-XXX), unique among
// open lobbies and kept until the lobby closes. A private lobby is never listed: only a join that
// brings its code reaches it. A host that opens its lobby again (after a relay restart, later a
// host migration) asks for its old code back with "room_code", and gets it unless another open
// lobby has it.
//
// Every line is JSON. Client -> relay:
//
//	{"t":"hello","proto":4,"pass":..,"name":..,"ver":<mod>,"net":<bridge>,"build":<game build>,"pid":<id>}
//	{"t":"list","sub":true}                      lobbies now (and on every change while sub is set)
//	{"t":"lobby_open","name":..,"host":..,"players":1,"max":4,"locked":false,"accepting":true,
//	 "privacy":"public|private","room_code":<optional: the code to keep>}
//	{"t":"lobby_update", any of name/players/max/locked/accepting/privacy}   (also a heartbeat)
//	{"t":"lobby_beat"}                           heartbeat, every 10 s; 3 missed drops the lobby
//	{"t":"lobby_close"}
//	{"t":"join_req","lobby":id or "room_code":code,"pass":<lobby password>,"pid":..,"name":..}
//	   A member coming back after a relay restart adds "host_pid": the code must then also belong
//	   to that host's lobby. Such a request costs no wrong-code attempt: whether the code or the
//	   pid was wrong, the answer is the same "bad_code", so it tells a guesser nothing.
//	{"t":"join_ans","req":N,"ok":true|false,"reason":"full|banned|password|closed|bad_code|duplicate_id|game_build"}   (host only)
//	{"t":"tun","to":<peer id>,"d":<any JSON>}    through the relay (host -> a member, member -> host)
//	{"t":"kick","id":<peer id>}                  host only
//	{"t":"leave_lobby"}
//
// Relay -> client:
//
//	welcome, lobbies (public lobbies only), lobby_opened (with room_code), lobby_closed,
//	join_ask (to the host; with_code: the join brought the room code), join_result (ok: with
//	room_code; refused: also "bad_code" for a wrong code or a private lobby without it, and
//	"rate_limited" after too many wrong codes), join_peer (to the host: who joined, with the
//	one-time token), member_left, kicked, tun, error.

import (
	"bufio"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"net"
	"sort"
	"strings"
	"time"
)

// codeAlphabet has no look-alike characters (no 0/O, 1/I/L).
const codeAlphabet = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"

const codeLen = 6

// normCode turns what a player typed ("abc-def", "ABC DEF") into a code, or "" if it is not one.
func normCode(c string) string {
	var b strings.Builder
	for _, r := range strings.ToUpper(c) {
		switch {
		case r == '-' || r == ' ':
		case strings.ContainsRune(codeAlphabet, r) && b.Len() < codeLen+1:
			b.WriteRune(r)
		default:
			return ""
		}
	}
	if b.Len() != codeLen {
		return ""
	}
	return b.String()
}

func newCode() string {
	b := make([]byte, codeLen)
	rand.Read(b)
	for i := range b {
		b[i] = codeAlphabet[int(b[i])%len(codeAlphabet)]
	}
	return string(b)
}

type peer struct {
	id              int
	name, pid       string
	ver, net, build string
	out             chan []byte
	sub             bool
	hosting         *lobby // the lobby this peer hosts
	member          *lobby // the lobby this peer joined as a client
	ip              string
}

type lobby struct {
	id        string
	name      string
	host      string // host's display name
	hostPeer  *peer
	players   int
	max       int
	locked    bool
	accepting bool
	private   bool   // listed nowhere: reached only with the code
	code      string // the room code
	lastBeat  time.Time
	members   map[int]*peer
}

type pendingJoin struct {
	req      int
	client   *peer
	lobby    *lobby
	pid      string
	name     string
	timer    *time.Timer
	withCode bool // the request came with the lobby's room code
}

// code is the room code to echo in the join's answer: only to a player who brought it.
func (pj *pendingJoin) code() string {
	if pj.withCode {
		return pj.lobby.code
	}
	return ""
}

type inMsg struct {
	T         string
	Sub       bool
	Lobby     string
	Name      *string
	Host      *string
	Players   *int
	Max       *int
	Locked    *bool
	Accepting *bool
	Privacy   *string
	RoomCode  string `json:"room_code"`
	HostPID   string `json:"host_pid"`
	Pass      string
	PID       string
	Req       int
	OK        bool
	Reason    string
	ID        int
	To        int
	D         json.RawMessage
}

func token(n int) string {
	b := make([]byte, n)
	rand.Read(b)
	return hex.EncodeToString(b)
}

func (p *peer) send(m any) {
	b, err := json.Marshal(m)
	if err != nil {
		return
	}
	select {
	case p.out <- append(b, '\n'):
	default: // slow consumer: drop rather than stall the relay
	}
}

func (p *peer) fail(code, msg string) {
	p.send(map[string]any{"t": "error", "code": code, "msg": msg})
}

func (s *server) handlePeer(conn net.Conn, sc *bufio.Scanner, h helloMsg, remote string) {
	s.mu.Lock()
	s.nextID++
	p := &peer{id: s.nextID, name: h.Name, pid: clip(h.PID, 24), ver: clip(h.Ver, 24), net: clip(h.Net, 24),
		build: clip(h.Build, 64), out: make(chan []byte, s.cfg.SendBuffer), ip: hostOf(conn.RemoteAddr())}
	s.peers[p.id] = p
	s.mu.Unlock()
	done := startWriter(conn, p.out)

	p.send(map[string]any{"t": "welcome", "id": p.id, "relay": Version, "proto": RelayProto,
		"name": s.cfg.Name, "motd": s.cfg.MOTD,
		"max_players": s.cfg.MaxPlayers, "heartbeat": s.cfg.BeatEvery.Seconds()})
	s.logf("%s: #%d %q connected (mod %s, net %s, build %s)", p.ip, p.id, p.name, p.ver, p.net, p.build)

	for {
		conn.SetReadDeadline(time.Now().Add(s.cfg.IdleTimeout))
		if !sc.Scan() {
			break
		}
		var m inMsg
		if err := json.Unmarshal(sc.Bytes(), &m); err != nil {
			continue
		}
		if m.T == "ping" {
			p.send(map[string]any{"t": "pong"})
			continue
		}
		s.mu.Lock()
		s.onMessage(p, &m)
		s.mu.Unlock()
	}

	s.mu.Lock()
	s.dropPeer(p)
	s.mu.Unlock()
	close(p.out)
	<-done
	s.logf("%s: #%d %q disconnected", p.ip, p.id, p.name)
}

// onMessage runs with s.mu held.
func (s *server) onMessage(p *peer, m *inMsg) {
	switch m.T {
	case "list":
		p.sub = m.Sub
		s.sendList(p)
	case "lobby_open":
		s.openLobby(p, m)
	case "lobby_update":
		l := p.hosting
		if l == nil {
			p.fail("not_hosting", "open a lobby first")
			return
		}
		if m.Name != nil {
			l.name = clip(*m.Name, 40)
		}
		if m.Max != nil {
			l.max = clampMax(*m.Max, s.cfg.MaxPlayers)
		}
		if m.Players != nil {
			l.players = *m.Players
		}
		if l.players < 1 {
			l.players = 1
		}
		if m.Locked != nil {
			l.locked = *m.Locked
		}
		if m.Accepting != nil {
			l.accepting = *m.Accepting
		}
		if m.Privacy != nil {
			l.private = *m.Privacy == "private"
		}
		l.lastBeat = time.Now()
		s.notifyList()
	case "lobby_beat":
		if l := p.hosting; l != nil {
			l.lastBeat = time.Now()
		}
	case "lobby_close":
		if l := p.hosting; l != nil {
			s.closeLobby(l, "closed")
		}
	case "join_req":
		s.joinRequest(p, m)
	case "join_ans":
		s.joinAnswer(p, m)
	case "tun":
		s.tunnel(p, m)
	case "kick":
		l := p.hosting
		if l == nil {
			p.fail("not_host", "only a lobby's host can kick")
			return
		}
		if t := l.members[m.ID]; t != nil {
			s.removeMember(l, t, "kicked")
		}
	case "leave_lobby":
		if l := p.member; l != nil {
			s.removeMember(l, p, "left")
		}
	}
}

func clampMax(n, limit int) int {
	if n < 2 {
		n = 2
	}
	if n > limit {
		n = limit
	}
	return n
}

func (s *server) openLobby(p *peer, m *inMsg) {
	if p.hosting != nil {
		p.fail("already_hosting", "this connection already hosts a lobby")
		return
	}
	if p.member != nil {
		p.fail("busy", "leave the lobby you joined first")
		return
	}
	if len(s.lobbies) >= s.cfg.MaxLobbies {
		p.fail("relay_full", "this relay has no room for another lobby")
		return
	}
	l := &lobby{name: p.name + "'s Library", host: p.name, hostPeer: p, players: 1, max: 4, accepting: true,
		lastBeat: time.Now(), members: map[int]*peer{}}
	if m.Name != nil && *m.Name != "" {
		l.name = clip(*m.Name, 40)
	}
	if m.Host != nil && *m.Host != "" {
		l.host = clip(*m.Host, 32)
	}
	if m.Max != nil {
		l.max = *m.Max
	}
	l.max = clampMax(l.max, s.cfg.MaxPlayers)
	if m.Players != nil && *m.Players > 0 {
		l.players = *m.Players
	}
	if m.Locked != nil {
		l.locked = *m.Locked
	}
	if m.Accepting != nil {
		l.accepting = *m.Accepting
	}
	if m.Privacy != nil {
		l.private = *m.Privacy == "private"
	}
	for {
		l.id = token(4)
		if s.lobbies[l.id] == nil {
			break
		}
	}
	if c := normCode(m.RoomCode); c != "" && s.codes[c] == nil {
		l.code = c // the host keeps its code (the relay restarted, or the host moved)
	}
	for l.code == "" {
		if c := newCode(); s.codes[c] == nil {
			l.code = c
		}
	}
	s.lobbies[l.id] = l
	s.codes[l.code] = l
	p.hosting = l
	p.send(map[string]any{"t": "lobby_opened", "lobby": l.id, "max": l.max, "room_code": l.code})
	s.logf("#%d opened lobby %s %q (max %d, locked=%v, private=%v)", p.id, l.id, l.name, l.max, l.locked, l.private)
	s.notifyList()
}

// compat says why p cannot play in l ("" = it can).
func compat(p *peer, l *lobby) string {
	h := l.hostPeer
	if p.net != h.net {
		return "net_version"
	}
	// An unknown build (empty, or "unknown": the game could not read its own executable) never
	// matches: nobody joins it and it joins nobody.
	if p.build == "" || p.build == "unknown" || p.build != h.build {
		return "game_build"
	}
	return ""
}

func (s *server) listFor(p *peer) []map[string]any {
	ls := make([]*lobby, 0, len(s.lobbies))
	for _, l := range s.lobbies {
		if l.accepting && !l.private {
			ls = append(ls, l)
		}
	}
	sort.Slice(ls, func(i, j int) bool {
		if ls[i].name != ls[j].name {
			return ls[i].name < ls[j].name
		}
		return ls[i].id < ls[j].id
	})
	out := make([]map[string]any, 0, len(ls))
	for _, l := range ls {
		reason := compat(p, l)
		out = append(out, map[string]any{
			"id": l.id, "name": l.name, "host": l.host, "host_pid": l.hostPeer.pid, "players": l.players, "max": l.max,
			"locked": l.locked, "full": l.players >= l.max, "ver": l.hostPeer.ver,
			"net": l.hostPeer.net, "build": l.hostPeer.build,
			"compatible": reason == "", "reason": reason,
		})
	}
	return out
}

func (s *server) sendList(p *peer) {
	p.send(map[string]any{"t": "lobbies", "relay": s.cfg.Name, "motd": s.cfg.MOTD, "lobbies": s.listFor(p)})
}

func (s *server) notifyList() {
	for _, p := range s.peers {
		if p.sub {
			s.sendList(p)
		}
	}
}

// codeLimited says whether ip made too many wrong-code attempts in the last minute (s.mu held).
func (s *server) codeLimited(ip string, failed bool) bool {
	now := time.Now()
	recent := s.codeFails[ip][:0]
	for _, t := range s.codeFails[ip] {
		if now.Sub(t) < time.Minute {
			recent = append(recent, t)
		}
	}
	if failed {
		recent = append(recent, now)
	}
	if len(recent) == 0 {
		delete(s.codeFails, ip)
	} else {
		s.codeFails[ip] = recent
	}
	return s.cfg.AuthLimit > 0 && len(recent) >= s.cfg.AuthLimit
}

func (s *server) joinRequest(p *peer, m *inMsg) {
	fail := func(reason string) {
		p.send(map[string]any{"t": "join_result", "ok": false, "lobby": m.Lobby, "room_code": m.RoomCode,
			"reason": reason})
	}
	var l *lobby
	withCode := false
	if m.RoomCode != "" {
		resume := m.HostPID != ""
		if !resume && s.codeLimited(p.ip, false) {
			fail("rate_limited")
			return
		}
		c := normCode(m.RoomCode)
		l = s.codes[c]
		if l != nil && resume && l.hostPeer.pid != m.HostPID {
			l = nil
		}
		if l == nil || (m.Lobby != "" && l.id != m.Lobby) {
			if !resume {
				s.codeLimited(p.ip, true)
			}
			s.debugf("%s: #%d tried a wrong room code", p.ip, p.id)
			fail("bad_code")
			return
		}
		withCode = true
	} else {
		l = s.lobbies[m.Lobby]
	}
	switch {
	case l == nil:
		fail("gone")
	case l.private && !withCode:
		fail("bad_code")
	case p.hosting != nil || p.member != nil:
		fail("busy")
	case !l.accepting:
		fail("closed")
	case compat(p, l) == "game_build":
		fail("game_build") // a different game build: the mod versions may match
	case compat(p, l) != "":
		fail("update_required")
	case l.players >= l.max:
		fail("full")
	default:
		s.nextReq++
		pj := &pendingJoin{req: s.nextReq, client: p, lobby: l, pid: clip(m.PID, 24), withCode: withCode}
		if m.Name != nil {
			pj.name = clip(*m.Name, 32)
		}
		if pj.pid == "" {
			pj.pid = p.pid
		}
		if pj.name == "" {
			pj.name = p.name
		}
		pj.timer = time.AfterFunc(s.cfg.JoinWait, func() {
			s.mu.Lock()
			defer s.mu.Unlock()
			if s.pending[pj.req] == pj {
				delete(s.pending, pj.req)
				pj.client.send(map[string]any{"t": "join_result", "ok": false, "lobby": l.id, "room_code": pj.code(),
					"reason": "timeout"})
			}
		})
		s.pending[pj.req] = pj
		l.hostPeer.send(map[string]any{"t": "join_ask", "req": pj.req, "id": p.id, "name": pj.name,
			"pid": pj.pid, "pass": m.Pass, "ver": p.ver, "net": p.net, "build": p.build, "with_code": withCode})
	}
}

func (s *server) joinAnswer(p *peer, m *inMsg) {
	pj := s.pending[m.Req]
	if pj == nil || pj.lobby != p.hosting {
		return // late, unknown or not this host's request
	}
	delete(s.pending, m.Req)
	pj.timer.Stop()
	c, l := pj.client, pj.lobby
	if !m.OK {
		reason := m.Reason
		switch reason {
		case "full", "banned", "password", "closed", "bad_code", "duplicate_id", "game_build":
		default:
			reason = "refused"
		}
		c.send(map[string]any{"t": "join_result", "ok": false, "lobby": l.id, "room_code": pj.code(), "reason": reason})
		return
	}
	tok := token(16)
	l.members[c.id] = c
	c.member = l
	c.send(map[string]any{"t": "join_result", "ok": true, "lobby": l.id, "name": l.name, "host_id": p.id,
		"host_name": l.host, "host_pid": p.pid, "token": tok, "room_code": l.code})
	p.send(map[string]any{"t": "join_peer", "req": pj.req, "id": c.id, "name": pj.name, "pid": pj.pid, "token": tok})
	s.logf("#%d joined lobby %s through the relay", c.id, l.id)
}

func (s *server) tunnel(p *peer, m *inMsg) {
	var to *peer
	if l := p.hosting; l != nil {
		to = l.members[m.To]
	} else if l := p.member; l != nil {
		to = l.hostPeer
	}
	if to == nil {
		return
	}
	to.send(map[string]any{"t": "tun", "from": p.id, "d": m.D})
}

func (s *server) removeMember(l *lobby, t *peer, reason string) {
	delete(l.members, t.id)
	t.member = nil
	t.send(map[string]any{"t": "lobby_closed", "lobby": l.id, "reason": reason})
	l.hostPeer.send(map[string]any{"t": "member_left", "id": t.id, "reason": reason})
	if reason == "kicked" {
		s.logf("#%d kicked #%d from lobby %s", l.hostPeer.id, t.id, l.id)
	}
}

func (s *server) closeLobby(l *lobby, reason string) {
	delete(s.lobbies, l.id)
	delete(s.codes, l.code)
	l.hostPeer.hosting = nil
	l.hostPeer.send(map[string]any{"t": "lobby_closed", "lobby": l.id, "reason": reason})
	for _, m := range l.members {
		m.member = nil
		m.send(map[string]any{"t": "lobby_closed", "lobby": l.id, "reason": reason})
	}
	for req, pj := range s.pending {
		if pj.lobby == l {
			pj.timer.Stop()
			delete(s.pending, req)
			pj.client.send(map[string]any{"t": "join_result", "ok": false, "lobby": l.id, "room_code": pj.code(),
				"reason": "gone"})
		}
	}
	s.logf("lobby %s closed (%s)", l.id, reason)
	s.notifyList()
}

func (s *server) dropPeer(p *peer) {
	delete(s.peers, p.id)
	if l := p.hosting; l != nil {
		s.closeLobby(l, "host_left")
	}
	if l := p.member; l != nil {
		delete(l.members, p.id)
		p.member = nil
		l.hostPeer.send(map[string]any{"t": "member_left", "id": p.id, "reason": "disconnected"})
	}
	for req, pj := range s.pending {
		if pj.client == p {
			pj.timer.Stop()
			delete(s.pending, req)
		}
	}
}

// reap drops lobbies whose host stopped sending heartbeats (3 missed).
func (s *server) reap() {
	every := s.cfg.BeatEvery / 4
	if every < 20*time.Millisecond {
		every = 20 * time.Millisecond
	}
	for range time.Tick(every) {
		s.mu.Lock()
		for _, l := range s.lobbies {
			if time.Since(l.lastBeat) > 3*s.cfg.BeatEvery {
				s.closeLobby(l, "timeout")
			}
		}
		s.mu.Unlock()
	}
}
