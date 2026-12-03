package main

// runRoom: one session, two ways in (plan: Hosting, Joining, Connection routes).
//
// One player's bridge hosts the hub (hub.go); everyone else links to that host. The way to the
// host is chosen per player and can change during the game (link.go):
//   - Steam: ISteamNetworkingMessages. Friends find the host's friends-only Steam lobby; players
//     who found the game in the relay's lobby list are introduced by the relay and bring its
//     one-time token (admit.go).
//   - Relay: the relay forwards the lines between the host and its players ("tun" messages).
// The host opens a lobby on the relay (lobby_open) so that players can find it, and answers the
// relay's join_ask for each player who wants in (join_ans).
//
// Until plan step 4 (explicit host and client roles) a bridge still looks for a game to join and
// hosts one itself when it finds none; when two players host at once, the one with the higher
// Steam id gives way while nobody has joined it.

import (
	"bytes"
	"crypto/subtle"
	"encoding/json"
	"fmt"
	"log"
	"math/rand"
	"os"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"time"
)

type steamMsg struct {
	from uint64
	data []byte
}

type lobbyCand struct{ friend, lobby uint64 }

const (
	evLobbyCreated = iota + 1 // lobby, ok
	evLobbyEntered            // lobby, ok
	evLobbyInvite             // lobby: the player accepted a friend's Steam invitation
)

type steamEvent struct {
	kind  int
	lobby uint64
	ok    bool
}

// steamNet is what runRoom needs from Steam (steam_windows.go; steam_fake.go in the tests).
type steamNet interface {
	myID() uint64
	personaName(id uint64) string
	send(to uint64, line []byte)
	receive() []steamMsg
	// events runs Steam's callbacks (or polls, in the game) and accepts sessions: from anyone
	// while hosting, else from the given peers.
	events(peers []uint64, hosting bool) []steamEvent
	friendLobbies(skip map[uint64]bool) []lobbyCand
	joinLobby(l uint64)
	createLobby()
	leaveLobby(l uint64)
	closeSession(id uint64)
	lobbyOwner(l uint64) uint64
	lobbyData(l uint64, key string) string
	setLobbyData(l uint64, key, val string)
	lobbyMembers(l uint64) []uint64
}

// A player id is the Steam id. Without Steam (tests) it is a random number above every Steam id.
const synthBit = uint64(1) << 63

func synthetic(key uint64) bool { return key&synthBit != 0 }

const lobbyKey = "librarianmp" // lobby data marking a LibrarianMP session (value: bridge version)

// msgType pulls "t" out of a JSON line without a full decode.
func msgType(line []byte) string {
	i := bytes.Index(line, []byte(`"t":"`))
	if i < 0 {
		return ""
	}
	rest := line[i+5:]
	if j := bytes.IndexByte(rest, '"'); j >= 0 {
		return string(rest[:j])
	}
	return ""
}

func parseKey(s string) uint64 {
	n, _ := strconv.ParseUint(s, 10, 64)
	return n
}

// lobbyInfo is one entry of the relay's lobby list.
type lobbyInfo struct {
	ID         string `json:"id"`
	Name       string `json:"name"`
	Host       string `json:"host"`
	HostSteam  string `json:"host_steam"`
	Players    int    `json:"players"`
	Max        int    `json:"max"`
	Locked     bool   `json:"locked"`
	Full       bool   `json:"full"`
	Compatible bool   `json:"compatible"`
	Reason     string `json:"reason"`
}

// relayMsg is every field the relay's messages use (relay/coord.go lists them).
type relayMsg struct {
	T         string          `json:"t"`
	ID        int             `json:"id"`
	From      int             `json:"from"`
	Req       int             `json:"req"`
	Msg       string          `json:"msg"`
	Code      string          `json:"code"`
	Reason    string          `json:"reason"`
	Lobby     string          `json:"lobby"`
	Name      string          `json:"name"`
	Steam     string          `json:"steam"`
	Pass      string          `json:"pass"`
	Token     string          `json:"token"`
	OK        bool            `json:"ok"`
	Forward   bool            `json:"forward"`
	HostID    int             `json:"host_id"`
	HostName  string          `json:"host_name"`
	HostSteam string          `json:"host_steam"`
	Beat      float64         `json:"heartbeat"`
	Lobbies   []lobbyInfo     `json:"lobbies"`
	D         json.RawMessage `json:"d"`
}

// A player on the host's side of a link.
type member struct {
	key     uint64
	name    string
	relayID int    // the player's id on the relay (0: came through the Steam lobby)
	relayOK bool   // the player is in the relay lobby, so the relay can carry its traffic
	tok     string // the relay's one-time token the player was admitted with ("": a Steam-lobby friend)
	link    *link
}

// The player's side of the link to the host.
type clientConn struct {
	key       uint64 // the host's id
	hostName  string
	relayID   int    // the host's id on the relay (0: joined through a Steam lobby)
	lobby     uint64 // the Steam lobby joined (0: through the relay)
	member    bool   // still a member of the host's relay lobby
	forward   bool   // the relay carries game traffic
	link      *link
	helloSent bool
	announced bool

	// The relay restarted: the player asks the host's new lobby for a new introduction.
	needRejoin  bool
	rejoinLobby string // the lobby asked (waiting for the answer)
	rejoinDone  bool   // introduced again; waiting for the link to take the token to the host
	lastRejoin  time.Time
	lostAt      time.Time // when the relay went away
}

// How long a player and a host wait for the other to come back after the relay went away.
const relayGrace = 90 * time.Second

// What the game can change while it runs (the mod sends {"t":"net_set",...}).
var netSet struct {
	mu         sync.Mutex
	route      string
	allowRelay bool
	ver        int
}

func setNetInit(route string, allowRelay bool) {
	netSet.mu.Lock()
	netSet.route, netSet.allowRelay, netSet.ver = normPref(route), allowRelay, 1
	netSet.mu.Unlock()
}

func setNet(route *string, allowRelay *bool) {
	netSet.mu.Lock()
	if route != nil {
		netSet.route = normPref(*route)
	}
	if allowRelay != nil {
		netSet.allowRelay = *allowRelay
	}
	netSet.ver++
	netSet.mu.Unlock()
}

func getNet() (string, bool, int) {
	netSet.mu.Lock()
	defer netSet.mu.Unlock()
	return netSet.route, netSet.allowRelay, netSet.ver
}

func relayError(code, msg string) string {
	switch code {
	case "wrong_password":
		return "the relay refused the password"
	case "relay_version":
		return "this relay needs a different mod version"
	case "rate_limited":
		return "too many wrong passwords: try again in a minute"
	}
	return msg
}

func joinWhy(reason string) string {
	switch reason {
	case "full":
		return "the game is full"
	case "password":
		return "wrong lobby password"
	case "banned":
		return "you can't join this game"
	case "closed":
		return "the game is not taking new players"
	case "update_required":
		return "the game needs a different mod version"
	case "gone":
		return "the game has ended"
	case "timeout":
		return "the host did not answer"
	}
	return "the host refused (" + reason + ")"
}

func runRoom(r *run, cfg config, sendCh chan []byte) {
	runtime.LockOSThread() // every Steam call from this one thread
	defer runtime.UnlockOSThread()

	var st steamNet
	if cfg.Mode != "relay" {
		s, err := openSteam(cfg)
		if err != nil {
			log.Printf("steam unavailable: %v", err)
		} else {
			st = s
		}
	}
	if st == nil && len(cfg.Servers) == 0 {
		status("error", "Steam is unavailable and config.json has no relay server")
		return
	}
	if strings.TrimSpace(cfg.Name) == "" {
		if st != nil {
			cfg.Name = st.personaName(st.myID())
		} else {
			cfg.Name = os.Getenv("USERNAME")
		}
	}
	var me uint64
	if st != nil {
		me = st.myID()
	} else {
		me = synthBit | uint64(rand.Int63())
	}
	if cfg.LobbyName == "" {
		cfg.LobbyName = cfg.Name + "'s Library"
	}
	maxPlayers := cfg.MaxPlayers
	if maxPlayers < 2 || maxPlayers > 8 {
		maxPlayers = 4
	}
	route, allowRelay, netVer := getNet()

	var rl *relayLink
	if len(cfg.Servers) > 0 {
		hello := mustLine(map[string]any{"t": "hello", "proto": 2, "pass": cfg.Password, "name": cfg.Name,
			"ver": cfg.modVer, "net": NetVersion, "build": "", "steam": strconv.FormatUint(me, 10)})
		rl = startRelayLink(r, cfg, hello)
	}
	mode := cfg.SteamHost
	if mode == "" {
		mode = "auto"
	}
	hostAfter := 6*time.Second + time.Duration(rand.Intn(3000))*time.Millisecond
	if cfg.HostAfter > 0 {
		hostAfter = time.Duration(cfg.HostAfter * float64(time.Second))
	}
	ways := []string{}
	if st != nil {
		ways = append(ways, "Steam")
	}
	if rl != nil {
		ways = append(ways, "the relay")
	}
	how := strings.Join(ways, " and ")

	const (
		stScan    = iota
		stJoining // a Steam lobby or a relay lobby is being joined
		stClient
		stCreating
		stHost
	)
	state := stScan
	var now time.Time
	var (
		steamLobby    uint64 // the Steam lobby this bridge hosts
		joinSteamLobb uint64 // the Steam lobby being joined
		joinRelayLobb string // the relay lobby being joined
		relayUp       bool
		relayLostAt   time.Time // the relay connection last went down
		relayForward  bool
		relayDown     string
		beatEvery     = 10 * time.Second
		lobbies       []lobbyInfo
		lobbyID       string // the lobby this bridge hosts on the relay
		lobbyAsked    time.Time
		lastBeat      time.Time
		lastPlayers   int
		cl            *clientConn
		h             *hub
		welcomed      bool
		lastHello     time.Time
		scanStart     = time.Now()
		lastScan      time.Time
		stateSince    time.Time
		lastAccept    time.Time
	)
	skipSteam := map[uint64]time.Time{} // Steam lobbies not to try again before then
	steamSkips := func() map[uint64]bool {
		m := map[uint64]bool{}
		for l, until := range skipSteam {
			if now.Before(until) {
				m[l] = true
			}
		}
		return m
	}
	skipRelay := map[string]time.Time{}
	members := map[uint64]*member{}
	byRelay := map[int]uint64{}
	adm := newAdmission()
	setState := func(s int) { state, stateSince = s, now }

	// --- the host's side ---------------------------------------------------------------------

	updateLobby := func() {
		if state != stHost || h == nil || rl == nil || lobbyID == "" {
			return
		}
		if n := h.count() + 1; n != lastPlayers {
			lastPlayers = n
			rl.sendJSON(map[string]any{"t": "lobby_update", "players": n, "max": maxPlayers})
		}
	}
	openLobby := func() {
		if rl == nil || !relayUp || state != stHost || lobbyID != "" || now.Sub(lobbyAsked) < 2*time.Second {
			return
		}
		lobbyAsked = now
		rl.sendJSON(map[string]any{"t": "lobby_open", "name": cfg.LobbyName, "host": cfg.Name, "players": 1,
			"max": maxPlayers, "locked": cfg.LobbyPassword != "", "accepting": true})
	}
	dropMember := func(key uint64) {
		mem := members[key]
		if mem == nil {
			return
		}
		delete(members, key)
		if mem.relayID != 0 {
			delete(byRelay, mem.relayID)
		}
		if st != nil && !synthetic(key) {
			st.closeSession(key)
		}
		if h != nil {
			h.remove(key)
		}
		updateLobby()
	}
	newMember := func(key uint64, name string, relayID int) *member {
		mem := &member{key: key, name: name, relayID: relayID, relayOK: relayID != 0}
		l := newLink(key, name, now)
		l.send = func(rt routeID, line []byte) {
			switch rt {
			case routeSteam:
				if st != nil {
					st.send(key, line)
				}
			case routeRelay:
				if rl != nil && mem.relayID != 0 {
					rl.tunnel(mem.relayID, line)
				}
			}
		}
		l.deliver = func(line []byte) {
			if h != nil {
				h.fromRemote(key, line, now)
			}
		}
		l.usable = func(rt routeID) bool {
			if rt == routeSteam {
				return st != nil && !synthetic(key)
			}
			return allowRelay && relayUp && relayForward && lobbyID != "" && mem.relayOK && mem.relayID != 0
		}
		l.closed = func(rt routeID) {
			if rt == routeSteam && st != nil {
				st.closeSession(key)
			}
		}
		mem.link = l
		members[key] = mem
		if relayID != 0 {
			byRelay[relayID] = key
		}
		return mem
	}
	startHub := func() {
		h = newHub(cfg.Name, func(addr uint64, line []byte) {
			if mem := members[addr]; mem != nil {
				mem.link.sendLine(line, now)
			}
		}, toLua)
		h.onRemove = func(addr uint64) { dropMember(addr) }
		h.timeoutFor = func(addr uint64) time.Duration {
			// A player on the relay route is kept a while longer when the relay itself went away: they
			// are coming back (a restart is not the player leaving).
			if mem := members[addr]; mem != nil && mem.link.hasActive && mem.link.active == routeRelay &&
				!relayLostAt.IsZero() && now.Sub(relayLostAt) < relayGrace {
				return relayGrace
			}
			return hubTimeout
		}
		lobbyID, lastPlayers = "", 0
		setState(stHost)
		openLobby()
		log.Printf("room: hosting through %s", how)
		status("hosting", "hosting; friends join through "+how)
	}
	stopHosting := func() {
		for key := range members {
			dropMember(key)
		}
		if rl != nil && lobbyID != "" {
			rl.sendJSON(map[string]any{"t": "lobby_close"})
		}
		if st != nil && steamLobby != 0 {
			st.leaveLobby(steamLobby)
		}
		steamLobby, lobbyID, h = 0, "", nil
		adm = newAdmission()
	}
	// hostOpen handles an open ("lo") from a player who is not yet a member, or a switch from one
	// who is. relayFrom is the relay id it came through (routeRelay).
	hostOpen := func(key uint64, rt routeID, relayFrom int, data []byte) {
		refuse := func(why string) {
			log.Printf("room: refused an open from %d over %s: %s", key, rt, why)
			line := []byte(fmt.Sprintf(`{"t":"lx","why":%q}`, why))
			if rt == routeSteam && st != nil {
				st.send(key, line)
			} else if rt == routeRelay && rl != nil {
				rl.tunnel(relayFrom, line)
			}
		}
		var fr frame
		if json.Unmarshal(data, &fr) != nil {
			return
		}
		mem := members[key]
		var pj *pendingJoin
		switch {
		case mem != nil && fr.Tok != "" && mem.tok != "" && subtle.ConstantTimeCompare([]byte(fr.Tok), []byte(mem.tok)) == 1 &&
			(rt == routeSteam || relayFrom == mem.relayID):
			// the same open again, on the same or the other route (the answer to the first one is
			// slow or was lost): it is still the start of that session, or the same rejoin
			mem.link.receive(rt, data, now)
			return
		case mem != nil && fr.Res && fr.Tok != "" && rt == routeRelay:
			// a player the relay introduced again after it restarted (new relay id, new token)
			var why string
			if pj, why = adm.take(key, fr.Tok, rt, relayFrom, now); why == "unknown" {
				return
			} else if why != "" {
				refuse(why)
				return
			}
			delete(byRelay, mem.relayID)
			mem.relayID, mem.relayOK, mem.tok = pj.relayID, true, fr.Tok
			byRelay[pj.relayID] = key
			log.Printf("room: %s is back on the relay", mem.name)
			mem.link.receive(rt, data, now)
			return
		case mem != nil && fr.Res: // a player moving to another route, or coming back on one
			if rt == routeRelay && relayFrom != mem.relayID {
				refuse("token")
				return
			}
			mem.link.receive(rt, data, now)
			return
		case mem != nil && fr.Tok == "" && mem.tok == "" && rt == routeSteam && mem.link.recvSeq == 0:
			// a Steam-lobby friend's first open again (nothing has come from them yet)
			mem.link.receive(rt, data, now)
			return
		case fr.Tok != "":
			var why string
			if pj, why = adm.take(key, fr.Tok, rt, relayFrom, now); why == "unknown" {
				return // the relay's introduction has not reached us yet: the player asks again
			} else if why != "" {
				refuse(why)
				return
			}
		case rt == routeSteam && st != nil && steamLobby != 0 && containsKey(st.lobbyMembers(steamLobby), key):
			// a friend who joined the Steam lobby brings no token
		case rt == routeSteam:
			// Not in our Steam lobby (yet: Steam can bring the player's first message before it
			// tells us they joined): say nothing, the player asks again. Strangers never get in.
			return
		default:
			refuse("token")
			return
		}
		if mem != nil { // a restarted player: a fresh session
			dropMember(key)
		}
		if fr.Res {
			refuse("nosession")
			return
		}
		if h == nil || h.count()+1 >= maxPlayers {
			refuse("full")
			return
		}
		name, relayID := fmt.Sprint("Player ", key%10000), 0
		if pj != nil {
			name, relayID = pj.name, pj.relayID
		} else if st != nil {
			name = st.personaName(key)
		}
		mem = newMember(key, name, relayID)
		mem.tok = fr.Tok
		mem.link.receive(rt, data, now)
	}

	// --- the player's side -------------------------------------------------------------------

	clientIn := func(data []byte) {
		switch t := msgType(data); t {
		case "ping":
		case "needhello":
			lastHello = now
			if cl != nil {
				cl.link.sendLine(mustLine(map[string]any{"t": "hello", "name": cfg.Name, "ver": NetVersion}), now)
			}
		default:
			if t == "welcome" {
				welcomed = true
			}
			toLua(data)
		}
	}
	startClient := func(key uint64, name string, relayID int, lobby uint64, tok string, forward bool) {
		c := &clientConn{key: key, hostName: name, relayID: relayID, lobby: lobby, member: relayID != 0, forward: forward}
		l := newLink(key, "host "+name, now)
		l.initiator, l.tok, l.pref = true, tok, route
		l.send = func(rt routeID, line []byte) {
			switch rt {
			case routeSteam:
				if st != nil {
					st.send(key, line)
				}
			case routeRelay:
				if rl != nil && c.relayID != 0 {
					rl.tunnel(c.relayID, line)
				}
			}
		}
		l.deliver = clientIn
		l.usable = func(rt routeID) bool {
			if rt == routeSteam {
				return st != nil && !synthetic(key)
			}
			return relayUp && c.relayID != 0 && c.member && c.forward
		}
		l.closed = func(rt routeID) {
			if rt == routeSteam && st != nil {
				st.closeSession(key)
			}
		}
		c.link, cl = l, c
		welcomed = false
		setState(stClient)
		status("connecting", "connecting to "+name+"'s session")
	}
	leaveHost := func() {
		if cl != nil {
			if cl.relayID != 0 && rl != nil && cl.member {
				rl.sendJSON(map[string]any{"t": "leave_lobby"})
			}
			if st != nil {
				if cl.lobby != 0 {
					st.leaveLobby(cl.lobby)
				}
				if !synthetic(cl.key) {
					st.closeSession(cl.key)
				}
			}
		}
		if st != nil && joinSteamLobb != 0 && (cl == nil || cl.lobby != joinSteamLobb) {
			st.leaveLobby(joinSteamLobb)
		}
		cl, joinSteamLobb, joinRelayLobb, welcomed = nil, 0, "", false
	}
	toScan := func(reason string) {
		if state == stHost {
			stopHosting()
		} else {
			leaveHost()
		}
		h = nil
		status("disconnected", reason)
		scanStart = now
		setState(stScan)
	}
	joinSteam := func(l uint64, why string) {
		log.Printf("steam: joining lobby %d (%s)", l, why)
		status("connecting", "Steam: joining "+why)
		joinSteamLobb = l
		st.joinLobby(l)
		setState(stJoining)
	}
	joinRelay := func(li lobbyInfo) {
		log.Printf("relay: joining %s's lobby %s", li.Host, li.ID)
		status("connecting", "relay: joining "+li.Host+"'s session")
		joinRelayLobb = li.ID
		rl.sendJSON(map[string]any{"t": "join_req", "lobby": li.ID, "steam": strconv.FormatUint(me, 10), "name": cfg.Name})
		setState(stJoining)
	}
	// bestLobby is the open lobby whose host has the lowest Steam id (below limit): a game this
	// bridge can join without a password.
	bestLobby := func(limit uint64) (lobbyInfo, bool) {
		var best lobbyInfo
		var bk uint64
		found := false
		for _, li := range lobbies {
			k := parseKey(li.HostSteam)
			if !li.Compatible || li.Full || li.Locked || k == me || k >= limit || now.Before(skipRelay[li.ID]) {
				continue
			}
			if !found || k < bk {
				best, bk, found = li, k, true
			}
		}
		return best, found
	}
	host := func() {
		if st != nil {
			log.Printf("steam: creating a friends-only lobby")
			status("connecting", "starting a session for your friends")
			st.createLobby()
			setState(stCreating)
			return
		}
		startHub()
	}

	// --- messages from the relay ----------------------------------------------------------------

	onRelay := func(line []byte) {
		var m relayMsg
		if json.Unmarshal(line, &m) != nil {
			return
		}
		switch m.T {
		case "welcome":
			relayUp, relayForward, relayDown = true, m.Forward, ""
			if m.Beat > 0 {
				beatEvery = time.Duration(m.Beat * float64(time.Second))
			}
			log.Printf("relay: connected as #%d (forwarding %v)", m.ID, m.Forward)
			rl.sendJSON(map[string]any{"t": "list", "sub": true})
			lobbyID = ""
			openLobby()
		case "_down":
			relayUp, lobbyID, relayDown, lobbies = false, "", m.Msg, nil
			relayLostAt = now
			// The relay numbers its connections from 1 again when it restarts: the old numbers
			// must not point at anyone.
			for _, mem := range members {
				mem.relayOK = false
				mem.relayID = 0
			}
			byRelay = map[int]uint64{}
			if cl != nil {
				cl.member = false
				if cl.relayID != 0 { // joined through the relay: ask the host's lobby again when it is back
					cl.relayID, cl.needRejoin, cl.rejoinDone, cl.rejoinLobby, cl.lostAt = 0, true, false, "", now
					cl.link.relayTok = ""
				}
			}
			if state == stJoining && joinRelayLobb != "" {
				joinRelayLobb = ""
				setState(stScan)
			}
			if state == stScan && st == nil {
				status("disconnected", m.Msg)
			}
		case "error":
			log.Printf("relay error: %s %s", m.Code, m.Msg)
			if st == nil {
				status("error", relayError(m.Code, m.Msg))
			}
		case "lobbies":
			lobbies = m.Lobbies
		case "lobby_opened":
			lobbyID, lastBeat, lastPlayers = m.Lobby, now, 1
			log.Printf("relay: lobby %s open", lobbyID)
			updateLobby()
		case "lobby_closed":
			switch {
			case state == stHost && m.Lobby == lobbyID:
				log.Printf("relay: our lobby closed (%s)", m.Reason)
				lobbyID = ""
				for _, mem := range members {
					mem.relayOK = false
				}
			case state == stClient && cl != nil && cl.relayID != 0:
				cl.member = false
				if m.Reason == "kicked" {
					toScan("you were removed from the session by the host")
				}
			}
		case "join_ask":
			if state != stHost || h == nil {
				rl.sendJSON(map[string]any{"t": "join_ans", "req": m.Req, "ok": false, "reason": "closed"})
				return
			}
			key, reason := parseKey(m.Steam), ""
			switch {
			case key == 0 || key == me:
				reason = "refused"
			case members[key] != nil: // coming back
			case h.count()+1 >= maxPlayers:
				reason = "full"
			case cfg.LobbyPassword != "" && m.Pass != cfg.LobbyPassword:
				reason = "password"
			}
			rl.sendJSON(map[string]any{"t": "join_ans", "req": m.Req, "ok": reason == "", "reason": reason})
		case "join_peer":
			if state != stHost {
				return
			}
			key := parseKey(m.Steam)
			adm.add(key, m.ID, m.Token, m.Name, now)
			if st != nil && !synthetic(key) { // both sides speak first: the Steam session opens at once
				st.send(key, []byte(`{"t":"lp"}`))
			}
		case "member_left":
			if key, ok := byRelay[m.ID]; ok {
				members[key].relayOK = false
			}
		case "join_result":
			if state == stClient && cl != nil && cl.needRejoin && m.Lobby == cl.rejoinLobby {
				cl.rejoinLobby = ""
				if !m.OK {
					log.Printf("relay: the host's lobby refused us again: %s", m.Reason)
					if m.Reason == "banned" || m.Reason == "password" {
						toScan("could not join again: " + joinWhy(m.Reason))
					}
					return // other reasons (full, closed...): ask again in a moment
				}
				log.Printf("relay: introduced to %s again", cl.hostName)
				cl.relayID, cl.member, cl.forward, cl.rejoinDone = m.HostID, true, m.Forward, true
				cl.link.relayTok = m.Token
				cl.link.lastReg = time.Time{}
				return
			}
			if state != stJoining || m.Lobby != joinRelayLobb {
				return
			}
			joinRelayLobb = ""
			if !m.OK {
				log.Printf("relay: join refused: %s", m.Reason)
				skipRelay[m.Lobby] = now.Add(10 * time.Second)
				status("disconnected", "could not join: "+joinWhy(m.Reason))
				scanStart = now
				setState(stScan)
				return
			}
			key := parseKey(m.HostSteam)
			if key == 0 {
				key = synthBit | uint64(m.HostID)
			}
			startClient(key, m.HostName, m.HostID, 0, m.Token, m.Forward)
		case "tun":
			switch {
			case state == stHost && h != nil:
				if key, ok := byRelay[m.From]; ok && msgType(m.D) == "lo" {
					hostOpen(key, routeRelay, m.From, m.D) // a route change, or a restarted player
				} else if ok {
					mem := members[key]
					mem.link.receive(routeRelay, m.D, now)
					h.touch(key, now)
				} else if msgType(m.D) == "lo" {
					for _, pj := range adm.pend {
						if pj.relayID == m.From {
							hostOpen(pj.key, routeRelay, m.From, m.D)
							break
						}
					}
				}
			case state == stClient && cl != nil && cl.relayID != 0 && m.From == cl.relayID:
				cl.link.receive(routeRelay, m.D, now)
			}
		}
	}

	onSteam := func(ev steamEvent) {
		switch ev.kind {
		case evLobbyCreated:
			if state != stCreating {
				return
			}
			if !ev.ok {
				log.Printf("steam: lobby creation failed")
				if rl != nil { // relay players can still join
					startHub()
					return
				}
				status("disconnected", "Steam lobby creation failed")
				setState(stScan)
				return
			}
			steamLobby = ev.lobby
			// The marker last: a friend who sees it sees the rest (they can enter the lobby the
			// moment it exists, before any of its data is written).
			st.setLobbyData(steamLobby, "room", cfg.Room)
			st.setLobbyData(steamLobby, "host", cfg.Name)
			st.setLobbyData(steamLobby, lobbyKey, NetVersion)
			log.Printf("steam: hosting lobby %d", steamLobby)
			startHub()
		case evLobbyEntered:
			if state != stJoining || ev.lobby != joinSteamLobb {
				return
			}
			owner := st.lobbyOwner(ev.lobby)
			v, room := st.lobbyData(ev.lobby, lobbyKey), st.lobbyData(ev.lobby, "room")
			if !ev.ok || v == "" || room != cfg.Room || owner == 0 || owner == me {
				log.Printf("steam: lobby %d not usable (ok %v, ver %q, room %q)", ev.lobby, ev.ok, v, room)
				// A lobby whose host has not written its data yet (it was just created) is tried
				// again at the next look; a wrong one is left alone for a while.
				wait := 30 * time.Second
				if ev.ok && v == "" && owner != 0 && owner != me {
					wait = time.Second
				}
				skipSteam[ev.lobby] = now.Add(wait)
				if ev.ok {
					st.leaveLobby(ev.lobby)
				}
				joinSteamLobb = 0
				setState(stScan)
				return
			}
			log.Printf("steam: joined lobby %d hosted by %s (%d)", ev.lobby, st.personaName(owner), owner)
			startClient(owner, st.personaName(owner), 0, ev.lobby, "", false)
		case evLobbyInvite:
			if (state == stScan || (state == stHost && h != nil && h.count() == 0)) && ev.lobby != steamLobby {
				if state == stHost {
					stopHosting()
					status("disconnected", "switching to a friend's session")
				}
				delete(skipSteam, ev.lobby)
				joinSteam(ev.lobby, "a friend's session (Steam invite)")
			}
		}
	}

	log.Printf("room: ready as %s (%d) through %s, route %s, steam_host %s", cfg.Name, me, how, route, mode)
	status("connecting", "looking for a friend's session ("+how+")")
	tick := time.NewTicker(15 * time.Millisecond)
	defer tick.Stop()
	for {
		select {
		case <-r.stop:
			if state == stHost {
				stopHosting()
			} else {
				leaveHost()
			}
			return
		case <-tick.C:
		}
		now = time.Now()

		if rt, ar, v := getNet(); v != netVer {
			netVer, route, allowRelay = v, rt, ar
			if cl != nil {
				cl.link.setPref(route, now)
			}
			log.Printf("room: route %s, relay allowed %v", route, allowRelay)
		}

		if st != nil {
			var peers []uint64
			if now.Sub(lastAccept) >= 500*time.Millisecond {
				lastAccept = now
				switch {
				case state == stHost:
					if steamLobby != 0 {
						peers = append(peers, st.lobbyMembers(steamLobby)...)
					}
					peers = append(peers, adm.keys()...)
					for k := range members {
						peers = append(peers, k)
					}
				case state == stClient && cl != nil:
					peers = []uint64{cl.key}
				}
			}
			for _, ev := range st.events(peers, state == stHost) {
				onSteam(ev)
			}
			for _, m := range st.receive() {
				switch {
				case state == stHost && h != nil:
					if msgType(m.data) == "lo" {
						hostOpen(m.from, routeSteam, 0, m.data) // a new player, a route change or a restart
					} else if mem := members[m.from]; mem != nil {
						mem.link.receive(routeSteam, m.data, now)
						h.touch(m.from, now)
					}
				case state == stClient && cl != nil && m.from == cl.key:
					cl.link.receive(routeSteam, m.data, now)
				}
			}
		}
		if rl != nil {
		relayIn:
			for {
				select {
				case line := <-rl.in:
					onRelay(line)
				default:
					break relayIn
				}
			}
		}

	gameOut:
		for {
			select {
			case line := <-sendCh:
				switch {
				case state == stHost && h != nil:
					h.fromLocal(line)
				case state == stClient && cl != nil && welcomed:
					cl.link.sendLine(line, now)
				}
			default:
				break gameOut
			}
		}

		switch state {
		case stScan:
			if mode == "host" {
				host()
				break
			}
			if now.Sub(lastScan) < 2*time.Second {
				break
			}
			lastScan = now
			if st != nil {
				if c := st.friendLobbies(steamSkips()); len(c) > 0 {
					joinSteam(c[0].lobby, st.personaName(c[0].friend)+"'s session")
					break
				}
			}
			if rl != nil && relayUp {
				if li, ok := bestLobby(^uint64(0)); ok {
					joinRelay(li)
					break
				}
			}
			if mode == "auto" && now.Sub(scanStart) > hostAfter {
				host()
			} else if st == nil && relayDown != "" {
				status("disconnected", relayDown)
			}
		case stJoining, stCreating:
			if now.Sub(stateSince) > 15*time.Second {
				log.Printf("room: joining or creating timed out")
				if state == stJoining && joinSteamLobb != 0 {
					skipSteam[joinSteamLobb] = now.Add(30 * time.Second)
					st.leaveLobby(joinSteamLobb)
				}
				if state == stJoining && joinRelayLobb != "" {
					skipRelay[joinRelayLobb] = now.Add(10 * time.Second)
				}
				joinSteamLobb, joinRelayLobb = 0, ""
				if state == stCreating && rl != nil {
					startHub() // relay players can still join
					break
				}
				setState(stScan)
			}
		case stClient:
			l := cl.link
			if cl.needRejoin && cl.rejoinDone && l.relayTok == "" {
				log.Printf("room: back on the relay")
				cl.needRejoin = false
			}
			if cl.needRejoin && !cl.rejoinDone && relayUp && now.Sub(cl.lastRejoin) >= 3*time.Second {
				cl.rejoinLobby = ""
				for _, li := range lobbies { // the host's lobby has a new id: find it by the host
					if parseKey(li.HostSteam) == cl.key && li.Compatible {
						cl.rejoinLobby, cl.lastRejoin = li.ID, now
						log.Printf("relay: asking %s's lobby %s to take us back", li.Host, li.ID)
						rl.sendJSON(map[string]any{"t": "join_req", "lobby": li.ID, "steam": strconv.FormatUint(me, 10), "name": cfg.Name})
						break
					}
				}
			}
			if cl.needRejoin && now.Sub(cl.lostAt) > relayGrace {
				log.Printf("room: the relay did not bring the host back")
				toScan("lost the connection to the host")
				break
			}
			l.tick(now)
			if l.opened() && !cl.helloSent {
				cl.helloSent, lastHello = true, now
				l.sendLine(mustLine(map[string]any{"t": "hello", "name": cfg.Name, "ver": NetVersion}), now)
				log.Printf("room: linked to %s through %s", cl.hostName, l.active)
			}
			if l.opened() && !welcomed && now.Sub(lastHello) > 5*time.Second {
				lastHello = now
				l.sendLine(mustLine(map[string]any{"t": "hello", "name": cfg.Name, "ver": NetVersion}), now)
			}
			if l.opened() && !cl.announced {
				cl.announced = true
				status("connecting", "connected to "+cl.hostName+" through "+l.active.String())
			}
			switch {
			case l.broken != "":
				log.Printf("room: link broken (%s)", l.broken)
				if l.broken == "token" || l.broken == "nosession" || l.broken == "gap" {
					skipRelay[joinRelayLobb] = now.Add(5 * time.Second)
				}
				toScan("lost the connection to the host (" + l.broken + ")")
			case !l.opened() && now.Sub(l.created) > 15*time.Second:
				log.Printf("room: the host could not be reached")
				toScan("could not reach the host")
			case l.opened() && now.Sub(l.lastAnyRx()) > hubTimeout && !cl.needRejoin:
				log.Printf("room: host went silent")
				toScan("the host left or the connection dropped")
			}
		case stHost:
			h.tick(now)
			adm.expire(now)
			for key, mem := range members {
				mem.link.tick(now)
				switch {
				case mem.link.broken != "":
					log.Printf("room: dropping %s: link broken (%s)", mem.name, mem.link.broken)
					dropMember(key)
				case h.peers[key] == nil && now.Sub(mem.link.lastAnyRx()) > hubTimeout:
					dropMember(key) // opened a link but never said hello
				}
			}
			updateLobby()
			openLobby()
			if rl != nil && lobbyID != "" && now.Sub(lastBeat) >= beatEvery {
				lastBeat = now
				rl.sendJSON(map[string]any{"t": "lobby_beat"})
			}
			// Two players who started at the same moment both host: the one with the higher
			// Steam id gives way while nobody has joined it yet.
			if h.count() > 0 || mode != "auto" || now.Sub(lastScan) < 5*time.Second {
				break
			}
			lastScan = now
			if st != nil {
				done := false
				for _, c := range st.friendLobbies(map[uint64]bool{steamLobby: true}) {
					if c.friend < me { // its room is checked once joined
						log.Printf("steam: another host found, joining them instead")
						stopHosting()
						status("disconnected", "joining a friend who was already hosting")
						joinSteam(c.lobby, st.personaName(c.friend)+"'s session")
						done = true
						break
					}
				}
				if done {
					break
				}
			}
			if rl != nil && relayUp {
				if li, ok := bestLobby(me); ok {
					log.Printf("relay: another host found (%s), joining them instead", li.Host)
					stopHosting()
					status("disconnected", "joining "+li.Host+", who was already hosting")
					joinRelay(li)
				}
			}
		}
	}
}

func containsKey(list []uint64, k uint64) bool {
	for _, x := range list {
		if x == k {
			return true
		}
	}
	return false
}
