package main

// runRoom: Steam and the relay at the same time ("mode": "both", and Steam mode inside the game).
//
// One player's bridge hosts the room (the hub, hub.go); everyone else links to that host, each
// through whichever way reaches it:
//   - Steam friends find the host's friends-only lobby and talk over ISteamNetworkingMessages;
//   - players on the relay find the host's announcement in the relay room and talk to it through
//     the relay, wrapped in tunnel messages addressed to the host's relay id.
// The relay itself stays a plain forwarder (no relay change): in this mode its own room, ids and
// join/leave only carry the tunnel; the game sees the hub's welcome/join/leave and ids.
//
// Relay messages used:
//   {"t":"lmphost","key":"lmphost:<tok>","own":true,"tok":"<tok>","name":..,"steam":"<id>"}
//       a host's announcement: remembered by the relay, so a player who connects later gets it,
//       and dropped when the host leaves.
//   {"t":"tun","to":<relay id>,"d":<one hub-protocol line>}
//
// When two players host at once, the one with the lower token keeps hosting and the other joins
// it while nobody has joined it yet. The token is the Steam id when Steam works (so this agrees
// with the Steam-only rule: the lower Steam id hosts), otherwise a random number above every
// Steam id.

import (
	"bufio"
	"bytes"
	"encoding/json"
	"fmt"
	"log"
	"math/rand"
	"net"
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

// steamNet is what runRoom needs from Steam (steam_windows.go).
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

const relayBit = uint64(1) << 63

const lobbyKey = "librarianmp" // lobby data marking a LibrarianMP session (value: bridge version)

// msgType pulls "t" out of a JSON line without a full decode.
func msgType(line []byte) string {
	i := strings.Index(string(line), `"t":"`)
	if i < 0 {
		return ""
	}
	rest := string(line[i+5:])
	if j := strings.IndexByte(rest, '"'); j >= 0 {
		return rest[:j]
	}
	return ""
}

func relayAddr(id int) uint64 { return relayBit | uint64(id) }

// --- the relay connection -------------------------------------------------------------------

// relayLink keeps a connection to the relay servers in cfg. Lines arrive on in; a lost
// connection arrives as {"t":"_down","msg":...}.
type relayLink struct {
	in  chan []byte
	out chan []byte
}

func startRelayLink(r *run, cfg config) *relayLink {
	l := &relayLink{in: make(chan []byte, 8192), out: make(chan []byte, 4096)}
	var mu sync.Mutex
	var conn net.Conn
	push := func(line []byte) {
		select {
		case l.in <- line:
		default:
		}
	}
	go func() { // writer
		ping := time.NewTicker(20 * time.Second)
		defer ping.Stop()
		for {
			var line []byte
			select {
			case <-r.stop:
				mu.Lock()
				if conn != nil {
					conn.Close()
				}
				mu.Unlock()
				return
			case <-ping.C:
				line = []byte(`{"t":"ping"}`)
			case line = <-l.out:
			}
			mu.Lock()
			c := conn
			mu.Unlock()
			if c == nil {
				continue
			}
			c.SetWriteDeadline(time.Now().Add(5 * time.Second))
			if _, err := c.Write(append(line, '\n')); err != nil {
				c.Close()
			}
		}
	}()
	go func() { // connect, read, reconnect
		backoff := time.Second
		for !r.stopped() {
			var c net.Conn
			var errs []string
			for _, ep := range cfg.Servers {
				cc, err := dial(ep)
				if err == nil {
					c = cc
					log.Printf("relay: connected to %s (tls=%v)", ep.Server, ep.TLS)
					break
				}
				errs = append(errs, ep.Server+": "+err.Error())
			}
			if c == nil {
				msg := strings.Join(errs, " | ")
				log.Printf("relay: %s", msg)
				push(mustLine(map[string]any{"t": "_down", "msg": msg}))
				r.sleep(backoff)
				if backoff < 30*time.Second {
					backoff *= 2
				}
				continue
			}
			if tc, ok := c.(*net.TCPConn); ok {
				tc.SetNoDelay(true)
			}
			hello := mustLine(map[string]any{"t": "hello", "room": cfg.Room, "pass": cfg.Password, "name": cfg.Name, "ver": NetVersion})
			c.Write(append(hello, '\n'))
			mu.Lock()
			conn = c
			mu.Unlock()
			if r.stopped() {
				c.Close()
			}
			sc := bufio.NewScanner(c)
			sc.Buffer(make([]byte, 4096), 256*1024)
			for {
				c.SetReadDeadline(time.Now().Add(70 * time.Second))
				if !sc.Scan() {
					break
				}
				line := sc.Bytes()
				if bytes.Contains(line, []byte(`"t":"pong"`)) {
					continue
				}
				if bytes.Contains(line, []byte(`"t":"welcome"`)) {
					backoff = time.Second
				}
				l.in <- append([]byte(nil), line...) // never drop room traffic
			}
			mu.Lock()
			conn = nil
			mu.Unlock()
			c.Close()
			if r.stopped() {
				return
			}
			msg := "relay connection lost"
			if err := sc.Err(); err != nil {
				msg = err.Error()
			}
			log.Printf("relay: %s", msg)
			push(mustLine(map[string]any{"t": "_down", "msg": msg}))
			r.sleep(backoff)
			if backoff < 30*time.Second {
				backoff *= 2
			}
		}
	}()
	return l
}

func (l *relayLink) send(line []byte) {
	select {
	case l.out <- line:
	default:
	}
}

func (l *relayLink) tunnel(to int, line []byte) {
	l.send([]byte(fmt.Sprintf(`{"t":"tun","to":%d,"d":%s}`, to, line)))
}

// --- the room ---------------------------------------------------------------------------------

type relayHost struct {
	id    int
	tok   uint64
	name  string
	steam uint64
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
	useRelay := len(cfg.Servers) > 0 && (cfg.Mode == "both" || st == nil)
	if st == nil && !useRelay {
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
	var rl *relayLink
	if useRelay {
		rl = startRelayLink(r, cfg)
	}
	var me, myTok uint64
	if st != nil {
		me = st.myID()
		myTok = me
	} else {
		myTok = relayBit | uint64(rand.Int63())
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
		stScan = iota
		stJoining
		stClient
		stCreating
		stHost
	)
	state := stScan
	var lobby, hostSteam uint64 // Steam lobby (joined or hosted); host reached through Steam
	hostRelay, myRelay := 0, 0  // host reached through the relay; my relay id (0 = not in the relay room)
	var hostTok uint64
	var h *hub
	skip := map[uint64]bool{}
	relayHosts := map[int]relayHost{}
	relayDown := ""
	scanStart := time.Now()
	var lastScan, stateSince, lastHostMsg, lastPing, lastHello, lastAccept time.Time
	welcomed := false
	setState := func(s int) { state, stateSince = s, time.Now() }

	linkSend := func(line []byte) {
		if hostRelay != 0 {
			if rl != nil {
				rl.tunnel(hostRelay, line)
			}
		} else if st != nil && hostSteam != 0 {
			st.send(hostSteam, line)
		}
	}
	hello := func() {
		lastHello = time.Now()
		linkSend(mustLine(map[string]any{"t": "hello", "name": cfg.Name, "ver": NetVersion, "room": cfg.Room}))
	}
	announceKey := "lmphost:" + strconv.FormatUint(myTok, 10)
	announce := func() {
		if rl != nil && myRelay != 0 {
			rl.send(mustLine(map[string]any{"t": "lmphost", "key": announceKey, "own": true,
				"tok": strconv.FormatUint(myTok, 10), "name": cfg.Name, "steam": strconv.FormatUint(me, 10)}))
		}
	}
	unannounce := func() {
		if rl != nil && myRelay != 0 {
			rl.send(mustLine(map[string]any{"t": "lmphost", "key": announceKey, "clear": true}))
		}
	}
	// stopHosting / leaveHost end my part in a room without telling the game (callers do).
	stopHosting := func() {
		if st != nil && lobby != 0 {
			st.leaveLobby(lobby)
		}
		unannounce()
		lobby, h = 0, nil
	}
	leaveHost := func() {
		if st != nil {
			if lobby != 0 {
				st.leaveLobby(lobby)
			}
			if hostSteam != 0 {
				st.closeSession(hostSteam)
			}
		}
		lobby, hostSteam, hostRelay, hostTok, welcomed = 0, 0, 0, 0, false
	}
	toScan := func(reason string) {
		if state == stHost {
			stopHosting()
		} else {
			leaveHost()
		}
		h = nil
		status("disconnected", reason)
		scanStart = time.Now()
		setState(stScan)
	}
	startHub := func() {
		h = newHub(cfg.Name, func(addr uint64, line []byte) {
			if addr&relayBit != 0 {
				if rl != nil {
					rl.tunnel(int(addr&^relayBit), line)
				}
			} else if st != nil {
				st.send(addr, line)
			}
		}, toLua)
		setState(stHost)
		announce()
		log.Printf("room: hosting through %s", how)
		status("hosting", "hosting; friends join through "+how)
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
	joinSteam := func(l uint64, why string) {
		log.Printf("steam: joining lobby %d (%s)", l, why)
		status("connecting", "Steam: joining "+why)
		lobby = l
		st.joinLobby(l)
		setState(stJoining)
	}
	joinRelay := func(rh relayHost) {
		log.Printf("relay: joining %s's session (relay #%d)", rh.name, rh.id)
		status("connecting", "relay: joined "+rh.name+"'s session")
		hostRelay, hostTok, hostSteam = rh.id, rh.tok, 0
		lastHostMsg, welcomed = time.Now(), false
		setState(stClient)
		hello()
	}
	// bestRelayHost is the announced host with the lowest token (below limit), if any.
	bestRelayHost := func(limit uint64) (relayHost, bool) {
		var best relayHost
		found := false
		for _, rh := range relayHosts {
			if rh.tok < limit && rh.tok != myTok && (!found || rh.tok < best.tok) {
				best, found = rh, true
			}
		}
		return best, found
	}

	clientIn := func(data []byte, now time.Time) {
		lastHostMsg = now
		switch t := msgType(data); t {
		case "ping":
		case "needhello":
			hello()
		default:
			if t == "welcome" {
				welcomed = true
			}
			toLua(data)
		}
	}

	onRelay := func(line []byte, now time.Time) {
		var m struct {
			T     string
			ID    int
			From  int
			To    int
			Msg   string
			Key   string
			Clear bool
			Tok   string
			Name  string
			Steam string
			D     json.RawMessage
		}
		if json.Unmarshal(line, &m) != nil {
			return
		}
		switch m.T {
		case "welcome":
			myRelay, relayDown = m.ID, ""
			relayHosts = map[int]relayHost{}
			log.Printf("relay: in room %s as #%d", cfg.Room, m.ID)
			if state == stHost {
				announce()
			}
		case "_down":
			wasIn := myRelay != 0
			myRelay, relayDown = 0, m.Msg
			relayHosts = map[int]relayHost{}
			switch {
			case state == stClient && hostRelay != 0:
				toScan("the relay connection dropped")
			case state == stHost && h != nil && wasIn:
				for addr := range h.peers {
					if addr&relayBit != 0 {
						h.remove(addr)
					}
				}
			case state == stScan && st == nil:
				status("disconnected", m.Msg)
			}
		case "error":
			log.Printf("relay error: %s", m.Msg)
			if st == nil {
				status("error", m.Msg)
			}
		case "leave":
			delete(relayHosts, m.ID)
			if state == stHost && h != nil {
				h.remove(relayAddr(m.ID))
			}
			if state == stClient && hostRelay == m.ID {
				toScan("the host left")
			}
		case "lmphost":
			if m.From == 0 || m.From == myRelay {
				return
			}
			if m.Clear {
				delete(relayHosts, m.From)
				return
			}
			tok, _ := strconv.ParseUint(m.Tok, 10, 64)
			sid, _ := strconv.ParseUint(m.Steam, 10, 64)
			relayHosts[m.From] = relayHost{id: m.From, tok: tok, name: m.Name, steam: sid}
			if state == stClient && hostRelay != 0 && tok == hostTok {
				hostRelay = m.From // the host reconnected to the relay
			}
		case "tun":
			if m.To != myRelay || myRelay == 0 || len(m.D) == 0 {
				return
			}
			switch {
			case state == stHost && h != nil:
				h.fromRemote(relayAddr(m.From), m.D, now)
			case state == stClient && hostRelay == m.From:
				clientIn(m.D, now)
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
			lobby = ev.lobby
			st.setLobbyData(lobby, lobbyKey, NetVersion)
			st.setLobbyData(lobby, "room", cfg.Room)
			st.setLobbyData(lobby, "host", cfg.Name)
			log.Printf("steam: hosting lobby %d", lobby)
			startHub()
		case evLobbyEntered:
			if state != stJoining || ev.lobby != lobby {
				return
			}
			owner := st.lobbyOwner(lobby)
			v, room := st.lobbyData(lobby, lobbyKey), st.lobbyData(lobby, "room")
			if !ev.ok || v == "" || room != cfg.Room || owner == 0 || owner == me {
				log.Printf("steam: lobby %d not usable (ok %v, ver %q, room %q)", lobby, ev.ok, v, room)
				skip[lobby] = true
				if ev.ok {
					st.leaveLobby(lobby)
				}
				lobby = 0
				setState(stScan)
				return
			}
			hostSteam, hostRelay, hostTok = owner, 0, owner
			lastHostMsg, welcomed = time.Now(), false
			setState(stClient)
			log.Printf("steam: joined lobby %d hosted by %s (%d)", lobby, st.personaName(owner), owner)
			status("connecting", "Steam: joined "+st.personaName(owner)+"'s session")
			hello()
		case evLobbyInvite:
			if (state == stScan || (state == stHost && h != nil && h.count() == 0)) && ev.lobby != lobby {
				if state == stHost {
					stopHosting()
					status("disconnected", "switching to a friend's session")
				}
				delete(skip, ev.lobby)
				joinSteam(ev.lobby, "a friend's session (Steam invite)")
			}
		}
	}

	log.Printf("room: ready as %s through %s, steam_host %s", cfg.Name, how, mode)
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
		now := time.Now()

		if st != nil {
			var peers []uint64
			if now.Sub(lastAccept) >= 500*time.Millisecond {
				lastAccept = now
				switch {
				case state == stHost && lobby != 0:
					peers = st.lobbyMembers(lobby)
				case state == stClient && hostSteam != 0:
					peers = []uint64{hostSteam}
				}
			}
			for _, ev := range st.events(peers, state == stHost) {
				onSteam(ev)
			}
			for _, m := range st.receive() {
				switch {
				case state == stHost && h != nil:
					h.fromRemote(m.from, m.data, now)
				case state == stClient && hostSteam != 0 && m.from == hostSteam:
					clientIn(m.data, now)
				}
			}
		}
		if rl != nil {
		relayIn:
			for {
				select {
				case line := <-rl.in:
					onRelay(line, now)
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
				case state == stClient && welcomed:
					linkSend(line)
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
				if c := st.friendLobbies(skip); len(c) > 0 {
					joinSteam(c[0].lobby, st.personaName(c[0].friend)+"'s session")
					break
				}
			}
			if rh, ok := bestRelayHost(^uint64(0)); ok {
				joinRelay(rh)
				break
			}
			if mode == "auto" && now.Sub(scanStart) > hostAfter {
				host()
			} else if st == nil && relayDown != "" {
				status("disconnected", relayDown)
			}
		case stJoining, stCreating:
			if now.Sub(stateSince) > 15*time.Second {
				log.Printf("steam: lobby step timed out")
				if state == stJoining && lobby != 0 {
					skip[lobby] = true
				}
				if state == stCreating && rl != nil {
					startHub() // relay players can still join
					break
				}
				lobby = 0
				setState(stScan)
			}
		case stClient:
			if now.Sub(lastPing) >= hubPingEvery {
				lastPing = now
				linkSend([]byte(`{"t":"ping"}`))
			}
			if !welcomed && now.Sub(lastHello) > 5*time.Second {
				hello()
			}
			if now.Sub(lastHostMsg) > hubTimeout {
				log.Printf("room: host went silent")
				toScan("the host left or the connection dropped")
			}
		case stHost:
			h.tick(now)
			// Two players who started at the same moment both host: the one with the higher token
			// gives way while nobody has joined it yet.
			if h.count() > 0 || mode != "auto" || now.Sub(lastScan) < 5*time.Second {
				break
			}
			lastScan = now
			if st != nil {
				done := false
				for _, c := range st.friendLobbies(map[uint64]bool{lobby: true}) {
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
			if rh, ok := bestRelayHost(myTok); ok {
				log.Printf("relay: another host found (%s), joining them instead", rh.name)
				stopHosting()
				status("disconnected", "joining "+rh.name+", who was already hosting")
				joinRelay(rh)
			}
		}
	}
}
