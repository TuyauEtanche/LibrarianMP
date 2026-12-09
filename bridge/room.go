package main

// runRoom: one session, through the relay (plan: Hosting, Joining).
//
// One player's bridge hosts the hub (hub.go); everyone else links to that host (link.go), and the
// relay forwards the lines between them ("tun" messages). The host opens a lobby on the relay
// (lobby_open) so that players can find it, and answers the relay's join_ask for each player who
// wants in (join_ans); the relay introduces the player with a one-time token (admit.go).
//
// Roles are explicit (plan step 4): a game hosts its own session as soon as its level loads
// ("hosting": false skips that), and becomes a client only when the player asks to join a game
// (net_join: Ctrl+F3 until the Lobby Browser). Leaving or losing that game makes it host its own
// again.

import (
	"bytes"
	"crypto/subtle"
	"encoding/json"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"runtime"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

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
	HostPID    string `json:"host_pid"`
	Players    int    `json:"players"`
	Max        int    `json:"max"`
	Locked     bool   `json:"locked"`
	Full       bool   `json:"full"`
	Compatible bool   `json:"compatible"`
	Reason     string `json:"reason"`
}

// relayMsg is every field the relay's messages use (relay/coord.go lists them).
type relayMsg struct {
	T          string          `json:"t"`
	ID         int             `json:"id"`
	From       int             `json:"from"`
	Req        int             `json:"req"`
	Msg        string          `json:"msg"`
	Code       string          `json:"code"`
	Reason     string          `json:"reason"`
	Lobby      string          `json:"lobby"`
	Name       string          `json:"name"`
	PID        string          `json:"pid"`
	Pass       string          `json:"pass"`
	Token      string          `json:"token"`
	OK         bool            `json:"ok"`
	HostID     int             `json:"host_id"`
	HostName   string          `json:"host_name"`
	HostPID    string          `json:"host_pid"`
	RoomCode   string          `json:"room_code"`
	WithCode   bool            `json:"with_code"`
	Build      string          `json:"build"`
	Beat       float64         `json:"heartbeat"`
	MaxPlayers int             `json:"max_players"` // welcome: the relay's ceiling per lobby
	Lobbies    []lobbyInfo     `json:"lobbies"`
	D          json.RawMessage `json:"d"`
}

// A player on the host's side of a link.
type member struct {
	key     uint64
	name    string
	relayID int    // the player's id on the relay (0 while the relay is away)
	relayOK bool   // the player is in the relay lobby, so the relay can carry its traffic
	tok     string // the relay's one-time token the player was admitted with
	link    *link
}

// The player's side of the link to the host.
type clientConn struct {
	key       uint64 // the host's id
	hostName  string
	relayID   int  // the host's id on the relay (0 while the relay is away)
	member    bool // still a member of the host's relay lobby
	link      *link
	helloSent bool
	announced bool

	// The relay restarted: the player asks the host's new lobby for a new introduction.
	roomCode    string // the room's code, to find the host's lobby again after a relay restart
	needRejoin  bool
	rejoinAsked bool // asked the relay to take us back (waiting for the answer)
	rejoinDone  bool // introduced again; waiting for the link to take the token to the host
	lastRejoin  time.Time
	lostAt      time.Time // when the relay went away
}

// How long a player and a host wait for the other to come back after the relay went away.
const relayGrace = 90 * time.Second

// healthEvery: how often bridge.log gets the health lines (tests shorten it).
var healthEvery = 60 * time.Second

// sortedKeys lists the members' keys in order, so the health lines keep one order.
func sortedKeys(m map[uint64]*member) []uint64 {
	ks := make([]uint64, 0, len(m))
	for k := range m {
		ks = append(ks, k)
	}
	sort.Slice(ks, func(i, j int) bool { return ks[i] < ks[j] })
	return ks
}

// What the host can change while it runs (the mod sends {"t":"net_set",...}).
var netSet struct {
	mu         sync.Mutex
	maxPlayers int
	accepting  bool
	private    bool
	ver        int
}

func setNetInit(maxPlayers int, private bool) {
	netSet.mu.Lock()
	netSet.maxPlayers, netSet.accepting, netSet.private, netSet.ver = requestedPlayers(maxPlayers), true, private, 1
	netSet.mu.Unlock()
	cmds.mu.Lock()
	cmds.q = nil // a new run: nothing asked of the last one carries over
	cmds.mu.Unlock()
}

func setNet(maxPlayers *int, accepting *bool, privacy *string) {
	netSet.mu.Lock()
	if maxPlayers != nil {
		netSet.maxPlayers = requestedPlayers(*maxPlayers)
	}
	if accepting != nil {
		netSet.accepting = *accepting
	}
	if privacy != nil {
		netSet.private = *privacy == "private"
	}
	netSet.ver++
	netSet.mu.Unlock()
}

type netSettings struct {
	maxPlayers int
	accepting  bool
	private    bool
	ver        int
}

func getNet() netSettings {
	netSet.mu.Lock()
	defer netSet.mu.Unlock()
	return netSettings{netSet.maxPlayers, netSet.accepting, netSet.private, netSet.ver}
}

// What the player asks of the session: join a game (Ctrl+F3 today, the Lobby Browser later) or
// leave the one they joined.
type command struct {
	join  bool
	lobby string // a relay lobby id; "": any open game
	code  string // a room code (instead of lobby)
	pass  string // the room's password
	leave bool
}

var cmds struct {
	mu sync.Mutex
	q  []command
}

func pushCommand(c command) {
	cmds.mu.Lock()
	if len(cmds.q) < 16 {
		cmds.q = append(cmds.q, c)
	}
	cmds.mu.Unlock()
}

func takeCommands() []command {
	cmds.mu.Lock()
	defer cmds.mu.Unlock()
	q := cmds.q
	cmds.q = nil
	return q
}

// notice is a short message for the player (the mod shows it on screen). code lets the mod add
// what to do (a key to press) without the bridge knowing the keys.
func notice(code, msg string, n int) {
	toLua(mustLine(map[string]any{"t": "notice", "code": code, "msg": msg, "n": n}))
}

// privacyOf: "public" or "private". A config from before privacy (who_can_join, or only
// lobby_password) is public: its password, if any, still locks the room.
func privacyOf(privacy string) string {
	if privacy == "private" {
		return privacy
	}
	return "public"
}

func privacyName(private bool) string {
	if private {
		return "private"
	}
	return "public"
}

// isLocked: a public room with a password. A private room needs its code instead (the plan keeps
// passwords to public rooms).
func isLocked(private bool, pass string) bool {
	return !private && pass != ""
}

// roomCodeAlphabet is the relay's (relay/coord.go): no look-alike characters.
const roomCodeAlphabet = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"

// normRoomCode turns what the player typed ("abc-def") into a room code, or "" if it is not one.
func normRoomCode(c string) string {
	var b strings.Builder
	for _, r := range strings.ToUpper(c) {
		switch {
		case r == '-' || r == ' ':
		case strings.ContainsRune(roomCodeAlphabet, r) && b.Len() < 7:
			b.WriteRune(r)
		default:
			return ""
		}
	}
	if b.Len() != 6 {
		return ""
	}
	return b.String()
}

// roomInfo tells the mod the room's code and privacy (shown to the host, and hidden by default).
func roomInfo(code string, private bool) {
	toLua(mustLine(map[string]any{"t": "room", "code": code, "privacy": privacyName(private)}))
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
	case "game_build":
		return "the game is on a different version than yours (or a version could not be checked)"
	case "duplicate_id":
		return "another player already uses your player id (a copied player-id.txt?)"
	case "update_required":
		return "the game needs a different mod version"
	case "gone":
		return "the game has ended"
	case "bad_code":
		return "no open room has this code: check it with the host"
	case "rate_limited":
		return "too many wrong codes: try again in a minute"
	case "timeout":
		return "the host did not answer"
	}
	return "the host refused (" + reason + ")"
}

func runRoom(r *run, cfg config, sendCh chan []byte) {
	if len(cfg.Servers) == 0 {
		status("error", "config.json has no relay server")
		return
	}
	if strings.TrimSpace(cfg.Name) == "" {
		cfg.Name = os.Getenv("USERNAME")
	}
	// The player's id for this run: it names the player to the host and the relay, and lets a
	// player find its host's lobby again after the relay restarted.
	me := playerID(filepath.Dir(filepath.Clean(curDir()))) // lasting across runs (player-id.txt)
	if cfg.LobbyName == "" {
		cfg.LobbyName = cfg.Name + "'s Library"
	}
	hostingOn := cfg.Hosting == nil || *cfg.Hosting
	if cfg.Privacy == "" && cfg.WhoCanJoin == "anyone" {
		cfg.LobbyPassword = "" // a config from before privacy: "anyone" left its password unused
	}
	ns := getNet()
	netVer, reqPlayers, accepting, private := ns.ver, ns.maxPlayers, ns.accepting, ns.private
	relayCeil := 0                                            // the relay's LMP_MAX_PLAYERS from its welcome (0: not known yet)
	maxPlayers, _ := effectiveCapacity(reqPlayers, relayCeil) // the effective capacity: join checks and listing use only this
	var lastCap [3]int
	// publishCapacity recomputes the effective capacity and tells the mod when any of the three changed.
	publishCapacity := func() {
		var why string
		maxPlayers, why = effectiveCapacity(reqPlayers, relayCeil)
		if cur := [3]int{reqPlayers, relayCeil, maxPlayers}; cur != lastCap {
			lastCap = cur
			log.Printf("room: capacity requested %d, relay ceiling %d, safety ceiling %d, effective %d", reqPlayers, relayCeil, SafetyCeiling, maxPlayers)
			toLua(mustLine(map[string]any{"t": "capacity", "requested": reqPlayers, "relay": relayCeil,
				"ceiling": SafetyCeiling, "effective": maxPlayers, "limited_by": why}))
		}
	}
	locked := isLocked(private, cfg.LobbyPassword)
	pid := strconv.FormatUint(me, 10)

	publishCapacity()
	hello := mustLine(map[string]any{"t": "hello", "proto": 4, "pass": cfg.Password, "name": cfg.Name,
		"ver": cfg.modVer, "net": NetVersion, "build": buildID(), "pid": pid})
	rl := startRelayLink(r, cfg, hello)

	const (
		stIdle    = iota // no session: hosting is off and the player has not joined a game
		stJoining        // a relay lobby is being joined
		stClient
		stHost
	)
	state := stIdle
	var now time.Time
	var (
		joinRelayLobb string // the relay lobby being joined
		joinCode      string // or the room code being joined
		roomCode      string // the code of the room this bridge hosts (kept for the whole session)
		relayUp       bool
		relayLostAt   time.Time // the relay connection last went down
		relayDown     string
		beatEvery     = 10 * time.Second
		lobbies       []lobbyInfo
		lobbyID       string // the lobby this bridge hosts on the relay
		lobbyAsked    time.Time
		lastBeat      time.Time
		lastPlayers   int
		lastMax       int
		lastAccepting bool
		lastPrivate   bool
		cl            *clientConn
		h             *hub
		welcomed      bool
		lastHello     time.Time
		stateSince    time.Time
	)
	skipRelay := map[string]time.Time{}
	members := map[uint64]*member{}
	byRelay := map[int]uint64{}
	adm := newAdmission()
	setState := func(s int) { state, stateSince = s, now }

	// --- the host's side ---------------------------------------------------------------------

	updateLobby := func() {
		if state != stHost || h == nil || lobbyID == "" {
			return
		}
		if n := h.count() + 1; n != lastPlayers || maxPlayers != lastMax || accepting != lastAccepting ||
			private != lastPrivate {
			lastPlayers, lastMax, lastAccepting, lastPrivate = n, maxPlayers, accepting, private
			rl.sendJSON(map[string]any{"t": "lobby_update", "players": n, "max": maxPlayers, "accepting": accepting,
				"privacy": privacyName(private), "locked": locked})
		}
	}
	openLobby := func() {
		if !relayUp || state != stHost || lobbyID != "" || now.Sub(lobbyAsked) < 2*time.Second {
			return
		}
		lobbyAsked = now
		// room_code: the code this session already had (the relay restarted), so it stays the same.
		rl.sendJSON(map[string]any{"t": "lobby_open", "name": cfg.LobbyName, "host": cfg.Name, "players": 1,
			"max": maxPlayers, "locked": locked, "accepting": accepting,
			"privacy": privacyName(private), "room_code": roomCode})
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
		if h != nil {
			h.remove(key)
		}
		updateLobby()
	}
	newMember := func(key uint64, name string, relayID int) *member {
		mem := &member{key: key, name: name, relayID: relayID, relayOK: relayID != 0}
		l := newLink(key, name, now)
		l.send = func(line []byte) {
			if mem.relayID != 0 {
				rl.tunnel(mem.relayID, line)
			}
		}
		l.deliver = func(line []byte) {
			if h != nil {
				h.fromRemote(key, line, now)
			}
		}
		l.usable = func() bool {
			return relayUp && lobbyID != "" && mem.relayOK && mem.relayID != 0
		}
		mem.link = l
		members[key] = mem
		if relayID != 0 {
			byRelay[relayID] = key
		}
		return mem
	}
	// seats is how many players besides the host hold a seat: hub peers, members whose link is
	// opening (not hub peers until their hello) and players accepted but not linked yet. except is
	// the player being decided. Join checks use this, never h.count() alone.
	seats := func(except uint64) int {
		n := len(members)
		if h != nil && h.count() > n {
			n = h.count()
		}
		return n + adm.held(func(k uint64) bool { return members[k] != nil }, except, now)
	}
	startHub := func() {
		h = newHub(cfg.Name, func(addr uint64, line []byte) {
			if mem := members[addr]; mem != nil {
				mem.link.sendLine(line, now)
			}
		}, toLua)
		h.onRemove = func(addr uint64) { dropMember(addr) }
		h.timeoutFor = func(addr uint64) time.Duration {
			// A player is kept a while longer when the relay itself went away: they are coming back
			// (a restart is not the player leaving).
			if !relayLostAt.IsZero() && now.Sub(relayLostAt) < relayGrace {
				return relayGrace
			}
			return hubTimeout
		}
		lobbyID, lastPlayers = "", 0
		setState(stHost)
		openLobby()
		log.Printf("room: hosting through the relay")
		status("hosting", "hosting; players join through the relay")
	}
	stopHosting := func() {
		for key := range members {
			dropMember(key)
		}
		if lobbyID != "" {
			rl.sendJSON(map[string]any{"t": "lobby_close"})
		}
		lobbyID, roomCode, h = "", "", nil
		adm = newAdmission()
	}
	// hostOpen handles an open ("lo") from a player who is not yet a member, or a repeat or resume
	// from one who is. relayFrom is the relay id it came through.
	hostOpen := func(key uint64, relayFrom int, data []byte) {
		refuse := func(why string) {
			log.Printf("room: refused an open from %d: %s", key, why)
			rl.tunnel(relayFrom, []byte(fmt.Sprintf(`{"t":"lx","why":%q}`, why)))
		}
		var fr frame
		if json.Unmarshal(data, &fr) != nil {
			return
		}
		mem := members[key]
		var pj *pendingJoin
		switch {
		case mem != nil && fr.Tok != "" && mem.tok != "" && subtle.ConstantTimeCompare([]byte(fr.Tok), []byte(mem.tok)) == 1 &&
			relayFrom == mem.relayID:
			// the same open again (the answer to the first one is slow or was lost): it is still the
			// start of that session, or the same rejoin
			mem.link.receive(data, now)
			return
		case mem != nil && fr.Res && fr.Tok != "":
			// a player the relay introduced again after it restarted (new relay id, new token)
			var why string
			if pj, why = adm.take(key, fr.Tok, relayFrom, now); why == "unknown" {
				return
			} else if why != "" {
				refuse(why)
				return
			}
			delete(byRelay, mem.relayID)
			mem.relayID, mem.relayOK, mem.tok = pj.relayID, true, fr.Tok
			byRelay[pj.relayID] = key
			log.Printf("room: %s is back on the relay", mem.name)
			mem.link.receive(data, now)
			return
		case mem != nil && fr.Res: // a player resuming its session
			if relayFrom != mem.relayID {
				refuse("token")
				return
			}
			mem.link.receive(data, now)
			return
		case fr.Tok != "":
			var why string
			if pj, why = adm.take(key, fr.Tok, relayFrom, now); why == "unknown" {
				return // the relay's introduction has not reached us yet: the player asks again
			} else if why != "" {
				refuse(why)
				return
			}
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
		if h == nil || !accepting {
			refuse("closed")
			return
		}
		if atCapacity(seats(key), maxPlayers) {
			refuse("full")
			return
		}
		mem = newMember(key, pj.name, pj.relayID)
		mem.tok = fr.Tok
		mem.link.receive(data, now)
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
	startClient := func(key uint64, name string, relayID int, tok string) {
		c := &clientConn{key: key, hostName: name, relayID: relayID, member: true}
		l := newLink(key, "host "+name, now)
		l.initiator, l.tok = true, tok
		l.send = func(line []byte) {
			if c.relayID != 0 {
				rl.tunnel(c.relayID, line)
			}
		}
		l.deliver = clientIn
		l.usable = func() bool { return relayUp && c.relayID != 0 && c.member }
		c.link, cl = l, c
		welcomed = false
		setState(stClient)
		status("connecting", "connecting to "+name+"'s session")
	}
	leaveHost := func() {
		if cl != nil && cl.relayID != 0 && cl.member {
			rl.sendJSON(map[string]any{"t": "leave_lobby"})
		}
		cl, joinRelayLobb, welcomed = nil, "", false
	}
	host := func() { startHub() }
	// endSession ends this game's part in a session (as host or player) and, with hosting on,
	// opens the player's own library again: whatever world they are in now is theirs to host.
	endSession := func(reason string) {
		if state == stHost {
			stopHosting()
		} else {
			leaveHost()
		}
		h = nil
		status("disconnected", reason)
		notice("ended", reason, 0) // on screen: why the game they were in or joining is gone
		setState(stIdle)
		if hostingOn {
			host()
		} else {
			status("idle", "not hosting (hosting is off)")
		}
	}
	// leaveForJoin closes the session this game hosts, or leaves the one it is in, before joining
	// another. The mod has already asked the player when that disconnects anyone.
	leaveForJoin := func(why string) {
		switch state {
		case stHost:
			if h != nil && h.count() > 0 {
				log.Printf("room: ending our session (%d players) to join another", h.count())
			}
			stopHosting()
		case stClient, stJoining:
			leaveHost()
		}
		h = nil
		status("disconnected", why)
	}
	joinRelay := func(li lobbyInfo, pass string) {
		log.Printf("relay: joining %s's lobby %s", li.Host, li.ID)
		status("connecting", "relay: joining "+li.Host+"'s session")
		joinRelayLobb, joinCode = li.ID, ""
		rl.sendJSON(map[string]any{"t": "join_req", "lobby": li.ID, "pid": pid, "name": cfg.Name, "pass": pass})
		setState(stJoining)
	}
	joinByCode := func(code, pass string) {
		log.Printf("relay: joining a room by its code")
		status("connecting", "relay: joining a room by its code")
		joinRelayLobb, joinCode = "", code
		rl.sendJSON(map[string]any{"t": "join_req", "room_code": code, "pid": pid, "name": cfg.Name, "pass": pass})
		setState(stJoining)
	}
	// openRelayLobby is the relay lobby to join when the player asks for any game: someone else's,
	// open, compatible and without a password (the Lobby Browser will ask for those), the fullest
	// first. Not the game this player is in.
	openRelayLobby := func() (lobbyInfo, bool) {
		var best lobbyInfo
		found := false
		for _, li := range lobbies {
			k := parseKey(li.HostPID)
			if !li.Compatible || li.Full || li.Locked || k == me || li.ID == lobbyID || now.Before(skipRelay[li.ID]) ||
				(cl != nil && k == cl.key) {
				continue
			}
			if !found || li.Players > best.Players || (li.Players == best.Players && li.Name < best.Name) {
				best, found = li, true
			}
		}
		return best, found
	}
	// join handles the player's "join a game": the lobby asked for, else an open game on the relay.
	join := func(c command) {
		target := c.lobby
		if state == stJoining {
			notice("busy", "already joining a game", 0)
			return
		}
		if c.code != "" {
			code := normRoomCode(c.code)
			switch {
			case code == "":
				notice("bad_code", "a room code is 6 letters and digits, like ABC-DEF", 0)
			case !relayUp:
				notice("none", "joining by code needs the relay, and it is not connected", 0)
			case code == roomCode && state == stHost:
				notice("none", "that is your own room's code", 0)
			default:
				leaveForJoin("joining a room by its code")
				joinByCode(code, c.pass)
			}
			return
		}
		if target != "" {
			for _, li := range lobbies {
				if li.ID == target {
					leaveForJoin("joining " + li.Host + "'s game")
					joinRelay(li, c.pass)
					return
				}
			}
			notice("none", "that game is no longer open", 0)
			return
		}
		if !relayUp {
			why := "the relay is not connected"
			if relayDown != "" {
				why += " (" + relayDown + ")"
			}
			notice("none", "no open game found: "+why, 0)
			return
		}
		if li, ok := openRelayLobby(); ok {
			leaveForJoin("joining " + li.Host + "'s game")
			joinRelay(li, c.pass)
			return
		}
		notice("none", "no open game found: ask a friend to load their library first", 0)
	}

	// --- messages from the relay ----------------------------------------------------------------

	onRelay := func(line []byte) {
		var m relayMsg
		if json.Unmarshal(line, &m) != nil {
			return
		}
		switch m.T {
		case "welcome":
			relayUp, relayDown = true, ""
			relayCeil = m.MaxPlayers
			publishCapacity()
			if m.Beat > 0 {
				beatEvery = time.Duration(m.Beat * float64(time.Second))
			}
			log.Printf("relay: connected as #%d", m.ID)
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
			if cl != nil { // ask the host's lobby again when the relay is back
				cl.member = false
				cl.relayID, cl.needRejoin, cl.rejoinDone, cl.rejoinAsked, cl.lostAt = 0, true, false, false, now
				cl.link.relayTok = ""
			}
			if state == stJoining && (joinRelayLobb != "" || joinCode != "") {
				joinRelayLobb, joinCode = "", ""
				endSession("could not join: lost the relay (" + m.Msg + ")")
			}
			if state == stIdle {
				status("disconnected", m.Msg)
			}
		case "error":
			log.Printf("relay error: %s %s", m.Code, m.Msg)
			status("error", relayError(m.Code, m.Msg))
		case "lobbies":
			lobbies = m.Lobbies
		case "lobby_opened":
			lobbyID, lastBeat, lastPlayers, lastMax, lastAccepting, lastPrivate = m.Lobby, now, 1, maxPlayers, accepting, private
			if m.RoomCode != roomCode {
				if roomCode != "" {
					log.Printf("relay: our room code was taken while the relay was away: the room has a new code")
				}
				roomCode = m.RoomCode
				roomInfo(roomCode, private)
			}
			log.Printf("relay: lobby %s open (private %v)", lobbyID, private)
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
					endSession("you were removed from the session by the host")
				}
			}
		case "join_ask":
			if state != stHost || h == nil {
				rl.sendJSON(map[string]any{"t": "join_ans", "req": m.Req, "ok": false, "reason": "closed"})
				return
			}
			key := parseKey(m.PID)
			mem := members[key]
			reason := joinReason(joinCheck{key: key, me: me, build: m.Build, myBuild: buildID(),
				known: mem != nil, live: mem != nil && mem.relayOK, accepting: accepting, private: private,
				withCode: m.WithCode, count: seats(key), capacity: maxPlayers, locked: locked, pass: m.Pass,
				lobbyPass: cfg.LobbyPassword})
			if reason == "duplicate_id" || reason == "game_build" {
				log.Printf("room: refused %q (pid %s): %s (their build %.12s, ours %.12s)", m.Name, m.PID, reason, m.Build, buildID())
			}
			if reason == "" {
				adm.reserve(key, now)
			}
			rl.sendJSON(map[string]any{"t": "join_ans", "req": m.Req, "ok": reason == "", "reason": reason})
		case "join_peer":
			if state != stHost {
				return
			}
			adm.add(parseKey(m.PID), m.ID, m.Token, m.Name, now)
		case "member_left":
			if key, ok := byRelay[m.ID]; ok {
				members[key].relayOK = false
			}
		case "join_result":
			if state == stClient && cl != nil && cl.needRejoin && cl.rejoinAsked {
				cl.rejoinAsked = false
				if m.OK && parseKey(m.HostPID) != cl.key { // not our host's room: leave it, ask again
					log.Printf("relay: the room with our host's code is someone else's: asking again")
					rl.sendJSON(map[string]any{"t": "leave_lobby"})
					return
				}
				if !m.OK {
					log.Printf("relay: the host's lobby refused us again: %s", m.Reason)
					if m.Reason == "banned" || m.Reason == "password" {
						endSession("could not join again: " + joinWhy(m.Reason))
					}
					return // other reasons (full, closed...): ask again in a moment
				}
				log.Printf("relay: introduced to %s again", cl.hostName)
				cl.relayID, cl.member, cl.rejoinDone = m.HostID, true, true
				cl.link.relayTok = m.Token
				return
			}
			if state != stJoining || (joinCode == "" && m.Lobby != joinRelayLobb) ||
				(joinCode != "" && m.RoomCode != joinCode) {
				return
			}
			joinRelayLobb, joinCode = "", ""
			if !m.OK {
				log.Printf("relay: join refused: %s", m.Reason)
				if m.Lobby != "" {
					skipRelay[m.Lobby] = now.Add(10 * time.Second)
				}
				endSession("could not join: " + joinWhy(m.Reason))
				return
			}
			key := parseKey(m.HostPID)
			if key == 0 {
				key = uint64(1)<<63 | uint64(m.HostID)
			}
			startClient(key, m.HostName, m.HostID, m.Token)
			if cl != nil {
				cl.roomCode = m.RoomCode
			}
		case "tun":
			switch {
			case state == stHost && h != nil:
				if key, ok := byRelay[m.From]; ok && msgType(m.D) == "lo" {
					hostOpen(key, m.From, m.D) // a repeat, a resume, or a restarted player
				} else if ok {
					mem := members[key]
					mem.link.receive(m.D, now)
					h.touch(key, now)
				} else if msgType(m.D) == "lo" {
					for _, pj := range adm.pend {
						if pj.relayID == m.From {
							hostOpen(pj.key, m.From, m.D)
							break
						}
					}
				}
			case state == stClient && cl != nil && cl.relayID != 0 && m.From == cl.relayID:
				cl.link.receive(m.D, now)
			}
		}
	}

	log.Printf("room: ready as %s (%s), hosting %v (private %v, password %v, max %d)", cfg.Name, pid, hostingOn, private,
		locked, maxPlayers)
	if hostingOn {
		host()
	} else {
		status("idle", "not hosting (hosting is off)")
	}
	tick := time.NewTicker(15 * time.Millisecond)
	defer tick.Stop()
	lastHealth := time.Now()
	if v, err := strconv.Atoi(os.Getenv("LMP_TEST_HEALTH_SECS")); err == nil && v > 0 { // tests: sooner
		healthEvery = time.Duration(v) * time.Second
	}
	statToLua.Store(0)
	statFromLua.Store(0)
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

		if now.Sub(lastHealth) >= healthEvery {
			secs := now.Sub(lastHealth).Seconds()
			lastHealth = now
			what := "no session"
			switch state {
			case stHost:
				what = fmt.Sprintf("hosting, %d player(s) linked", len(members))
			case stClient:
				if cl != nil {
					what = "in " + cl.hostName + "'s game"
				}
			case stJoining:
				what = "joining a session"
			}
			relay := "relay down"
			if relayUp {
				relay = "relay up"
			}
			var ms runtime.MemStats
			runtime.ReadMemStats(&ms)
			log.Printf("health: %s, %s | mod lines in %.1f/s, out %.1f/s, waiting to be sent %d | bridge heap %.1f MB, goroutines %d",
				what, relay, float64(statFromLua.Swap(0))/secs, float64(statToLua.Swap(0))/secs, len(sendCh),
				float64(ms.HeapAlloc)/(1<<20), runtime.NumGoroutine())
			for _, k := range sortedKeys(members) {
				log.Printf("health:   %s", members[k].link.health(now, secs))
			}
			if state == stClient && cl != nil {
				log.Printf("health:   %s", cl.link.health(now, secs))
			}
		}

		if ns := getNet(); ns.ver != netVer {
			if ns.private != private && roomCode != "" {
				roomInfo(roomCode, ns.private)
			}
			netVer, reqPlayers, accepting, private = ns.ver, ns.maxPlayers, ns.accepting, ns.private
			publishCapacity()
			locked = isLocked(private, cfg.LobbyPassword)
			log.Printf("room: max players %d, accepting %v, private %v", maxPlayers, accepting, private)
			updateLobby()
		}
		for _, c := range takeCommands() {
			switch {
			case c.join:
				join(c)
			case c.leave && (state == stClient || state == stJoining):
				name := "the"
				if cl != nil {
					name = cl.hostName + "'s"
				}
				endSession("you left " + name + " game")
			}
		}

	relayIn:
		for {
			select {
			case line := <-rl.in:
				onRelay(line)
			default:
				break relayIn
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
		case stJoining:
			if now.Sub(stateSince) > 15*time.Second {
				log.Printf("room: joining timed out")
				if joinRelayLobb != "" {
					skipRelay[joinRelayLobb] = now.Add(10 * time.Second)
				}
				joinRelayLobb, joinCode = "", ""
				endSession("could not join: the game did not answer")
			}
		case stClient:
			l := cl.link
			if cl.needRejoin && cl.rejoinDone && l.relayTok == "" {
				log.Printf("room: back on the relay")
				cl.needRejoin = false
			}
			if cl.needRejoin && !cl.rejoinDone && relayUp && now.Sub(cl.lastRejoin) >= 3*time.Second {
				// The host's lobby has a new id: find it by its room code (kept across the restart) and
				// the host's pid. A private room is not listed, so the list can't find it.
				cl.rejoinAsked, cl.lastRejoin = true, now
				log.Printf("relay: asking %s's room to take us back", cl.hostName)
				rl.sendJSON(map[string]any{"t": "join_req", "room_code": cl.roomCode, "host_pid": strconv.FormatUint(cl.key, 10),
					"pid": pid, "name": cfg.Name})
			}
			if cl.needRejoin && now.Sub(cl.lostAt) > relayGrace {
				log.Printf("room: the relay did not bring the host back")
				endSession("lost the connection to " + cl.hostName)
				break
			}
			l.tick(now)
			if l.opened() && !cl.helloSent {
				cl.helloSent, lastHello = true, now
				l.sendLine(mustLine(map[string]any{"t": "hello", "name": cfg.Name, "ver": NetVersion}), now)
				log.Printf("room: linked to %s", cl.hostName)
			}
			if l.opened() && !welcomed && now.Sub(lastHello) > 5*time.Second {
				lastHello = now
				l.sendLine(mustLine(map[string]any{"t": "hello", "name": cfg.Name, "ver": NetVersion}), now)
			}
			if l.opened() && !cl.announced {
				cl.announced = true
				status("connecting", "connected to "+cl.hostName)
			}
			switch {
			case l.broken != "":
				log.Printf("room: link broken (%s)", l.broken)
				switch l.broken {
				case "full", "closed":
					endSession("could not join: " + joinWhy(l.broken))
				default:
					endSession("lost the connection to " + cl.hostName + " (" + l.broken + ")")
				}
			case !l.opened() && now.Sub(l.created) > 15*time.Second && !cl.needRejoin:
				log.Printf("room: the host could not be reached")
				endSession("could not reach " + cl.hostName)
			case l.opened() && now.Sub(l.lastAnyRx()) > hubTimeout && !cl.needRejoin:
				log.Printf("room: host went silent")
				endSession(cl.hostName + " left or the connection dropped")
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
			if lobbyID != "" && now.Sub(lastBeat) >= beatEvery {
				lastBeat = now
				rl.sendJSON(map[string]any{"t": "lobby_beat"})
			}
		}
	}
}
