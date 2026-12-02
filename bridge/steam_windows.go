//go:build windows

package main

// Steam peer-to-peer mode. The bridge loads the game's own steam_api64.dll, starts Steam as the
// game (same app id), and:
//   - looks for a Steam friend whose bridge is hosting a LibrarianMP lobby and joins it; or, when
//     none is found, creates a friends-only lobby and hosts (the hub in hub.go);
//   - carries every message over ISteamNetworkingMessages (Valve's relays, NAT traversal, no ports
//     to open, no IP addresses shared).
// Steam's "Join game" on a friend in the friends list also works (GameLobbyJoinRequested).
//
// Inside the game (the DLL) Steam is already the game's: switching it to manual callback dispatch
// would take the game's own callbacks away. There the bridge polls instead: lobby results through
// ISteamUtils call results, and sessions are accepted for the lobby's members (pollInProcess).
// Steam's "Join game" invitation is not seen in that mode; friends' lobbies are still found.

import (
	"errors"
	"fmt"
	"log"
	"math/rand"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"sort"
	"strconv"
	"strings"
	"syscall"
	"time"
	"unsafe"
)

const (
	defaultAppID = 4197610 // Librarian: Tidy Up the Arcane Library!

	cbGameLobbyJoinRequested = 333
	cbLobbyEnter             = 504
	cbLobbyCreated           = 513
	cbAPICallCompleted       = 703
	cbSessionRequest         = 1251
	cbSessionFailed          = 1252

	lobbyFriendsOnly = 1
	sendReliable     = 8 | 32 // k_nSteamNetworkingSend_Reliable | AutoRestartBrokenSession
	friendFlagImmed  = 4      // k_EFriendFlagImmediate
)

type steamAPI struct {
	dll   *syscall.LazyDLL
	procs map[string]*syscall.LazyProc
	pipe  uintptr

	user, friends, mm, msgs, utils, sutils uintptr
	me                                     uint64
	appID                                  uint32

	calls []pendingCall // in-process: lobby call results still to collect
}

type pendingCall struct {
	h    uint64
	id   int32
	size uintptr
}

func (s *steamAPI) call(name string, args ...uintptr) uintptr {
	p := s.procs[name]
	if p == nil {
		p = s.dll.NewProc(name)
		s.procs[name] = p
	}
	r, _, _ := p.Call(args...)
	return r
}

func (s *steamAPI) callBool(name string, args ...uintptr) bool {
	return s.call(name, args...)&0xff != 0
}

func cbytes(str string) []byte { return append([]byte(str), 0) }

func cstring(p uintptr) string {
	if p == 0 {
		return ""
	}
	var b []byte
	for i := 0; i < 4096; i++ {
		c := *(*byte)(unsafe.Pointer(p + uintptr(i)))
		if c == 0 {
			break
		}
		b = append(b, c)
	}
	return string(b)
}

// findSteamDLL looks for the game's steam_api64.dll from the bridge's working directory
// (Librarian/Binaries/Win64).
func findSteamDLL() (string, error) {
	pats := []string{
		filepath.Join("..", "..", "..", "Engine", "Binaries", "ThirdParty", "Steamworks", "*", "Win64", "steam_api64.dll"),
		"steam_api64.dll",
	}
	for _, p := range pats {
		if m, _ := filepath.Glob(p); len(m) > 0 {
			sort.Strings(m)
			return filepath.Abs(m[len(m)-1])
		}
	}
	return "", errors.New("the game's steam_api64.dll was not found")
}

// detectAppID reads Steam's install manifest for this game folder.
func detectAppID() uint32 {
	root, err := filepath.Abs(filepath.Join("..", "..", ".."))
	if err != nil {
		return defaultAppID
	}
	steamapps := filepath.Dir(filepath.Dir(root))
	manifests, _ := filepath.Glob(filepath.Join(steamapps, "appmanifest_*.acf"))
	reDir := regexp.MustCompile(`"installdir"\s+"([^"]+)"`)
	reID := regexp.MustCompile(`"appid"\s+"(\d+)"`)
	for _, m := range manifests {
		b, err := os.ReadFile(m)
		if err != nil {
			continue
		}
		d := reDir.FindSubmatch(b)
		id := reID.FindSubmatch(b)
		if d != nil && id != nil && strings.EqualFold(string(d[1]), filepath.Base(root)) {
			if n, err := strconv.ParseUint(string(id[1]), 10, 32); err == nil {
				return uint32(n)
			}
		}
	}
	return defaultAppID
}

func initSteam(cfg config) (*steamAPI, error) {
	path, err := findSteamDLL()
	if err != nil {
		return nil, err
	}
	appID := cfg.SteamAppID
	if appID == 0 {
		appID = detectAppID()
	}
	os.Setenv("SteamAppId", strconv.FormatUint(uint64(appID), 10))
	os.Setenv("SteamGameId", strconv.FormatUint(uint64(appID), 10))

	s := &steamAPI{dll: syscall.NewLazyDLL(path), procs: map[string]*syscall.LazyProc{}, appID: appID}
	if err := s.dll.Load(); err != nil {
		return nil, fmt.Errorf("loading %s: %v", path, err)
	}
	if !s.callBool("SteamAPI_Init") {
		return nil, errors.New("SteamAPI_Init failed (is Steam running and logged in?)")
	}
	if !inProcess {
		s.call("SteamAPI_ManualDispatch_Init")
	}
	s.pipe = s.call("SteamAPI_GetHSteamPipe")
	s.user = s.call("SteamAPI_SteamUser_v021")
	s.friends = s.call("SteamAPI_SteamFriends_v017")
	s.mm = s.call("SteamAPI_SteamMatchmaking_v009")
	s.msgs = s.call("SteamAPI_SteamNetworkingMessages_SteamAPI_v002")
	s.utils = s.call("SteamAPI_SteamNetworkingUtils_SteamAPI_v004")
	s.sutils = s.call("SteamAPI_SteamUtils_v010")
	if s.user == 0 || s.friends == 0 || s.mm == 0 || s.msgs == 0 || s.utils == 0 || (inProcess && s.sutils == 0) {
		return nil, errors.New("a Steam interface is missing")
	}
	s.me = uint64(s.call("SteamAPI_ISteamUser_GetSteamID", s.user))
	if got := uint32(s.call("SteamAPI_ISteamUtils_GetAppID", s.sutils)); got != 0 {
		s.appID = got
	}
	s.call("SteamAPI_ISteamNetworkingUtils_InitRelayNetworkAccess", s.utils)
	log.Printf("steam: dll %s, app %d, me %d", path, s.appID, s.me)
	return s, nil
}

// --- networking ---------------------------------------------------------------------------

func (s *steamAPI) send(to uint64, line []byte) {
	if len(line) == 0 {
		return
	}
	id := new([24]uint64) // SteamNetworkingIdentity is 136 bytes
	s.call("SteamAPI_SteamNetworkingIdentity_SetSteamID64", uintptr(unsafe.Pointer(id)), uintptr(to))
	r := s.call("SteamAPI_ISteamNetworkingMessages_SendMessageToUser", s.msgs, uintptr(unsafe.Pointer(id)),
		uintptr(unsafe.Pointer(&line[0])), uintptr(len(line)), sendReliable, 0)
	runtime.KeepAlive(id)
	runtime.KeepAlive(line)
	if int32(r) != 1 {
		log.Printf("steam: send to %d failed (EResult %d)", to, int32(r))
	}
}

func (s *steamAPI) receive() []steamMsg {
	var out []steamMsg
	ptrs := make([]uintptr, 64)
	n := int(int32(s.call("SteamAPI_ISteamNetworkingMessages_ReceiveMessagesOnChannel", s.msgs, 0,
		uintptr(unsafe.Pointer(&ptrs[0])), uintptr(len(ptrs)))))
	for i := 0; i < n; i++ {
		m := ptrs[i]
		data := *(*uintptr)(unsafe.Pointer(m))
		size := *(*int32)(unsafe.Pointer(m + 8))
		from := uint64(s.call("SteamAPI_SteamNetworkingIdentity_GetSteamID64", m+16))
		if size > 0 && size < 1<<20 {
			b := make([]byte, size)
			copy(b, unsafe.Slice((*byte)(unsafe.Pointer(data)), size))
			out = append(out, steamMsg{from: from, data: b})
		}
		s.call("SteamAPI_SteamNetworkingMessage_t_Release", m)
	}
	return out
}

// --- callbacks ----------------------------------------------------------------------------

// pump runs Steam's callbacks; handle gets the callback id and a pointer valid only during the call.
func (s *steamAPI) pump(handle func(id int32, p uintptr)) {
	s.call("SteamAPI_ManualDispatch_RunFrame", s.pipe)
	var cb [3]uint64 // CallbackMsg_t: hUser int32, iCallback int32, pubParam ptr, cubParam int32
	for s.callBool("SteamAPI_ManualDispatch_GetNextCallback", s.pipe, uintptr(unsafe.Pointer(&cb))) {
		id := int32(cb[0] >> 32)
		param := uintptr(cb[1])
		if id == cbAPICallCompleted && param != 0 {
			hCall := *(*uint64)(unsafe.Pointer(param))
			expected := *(*int32)(unsafe.Pointer(param + 8))
			size := *(*uint32)(unsafe.Pointer(param + 12))
			if size < 8 {
				size = 8
			}
			buf := make([]uint64, (size+7)/8)
			var failed uint32
			if s.callBool("SteamAPI_ManualDispatch_GetAPICallResult", s.pipe, uintptr(hCall),
				uintptr(unsafe.Pointer(&buf[0])), uintptr(size), uintptr(expected), uintptr(unsafe.Pointer(&failed))) && failed&0xff == 0 {
				handle(expected, uintptr(unsafe.Pointer(&buf[0])))
			}
			runtime.KeepAlive(buf)
		} else if param != 0 {
			handle(id, param)
		}
		s.call("SteamAPI_ManualDispatch_FreeLastCallback", s.pipe)
	}
	runtime.KeepAlive(&cb)
}

// expect records a lobby call whose result pollInProcess collects (in-process only).
func (s *steamAPI) expect(h uintptr, id int32, size uintptr) {
	if inProcess && h != 0 {
		s.calls = append(s.calls, pendingCall{h: uint64(h), id: id, size: size})
	}
}

// pollInProcess stands in for pump inside the game: it collects finished lobby calls and accepts
// Steam sessions from the given peers (sending to a peer would accept them too).
func (s *steamAPI) pollInProcess(handle func(id int32, p uintptr), peers []uint64) {
	keep := s.calls[:0]
	for _, c := range s.calls {
		var failed uint32
		if !s.callBool("SteamAPI_ISteamUtils_IsAPICallCompleted", s.sutils, uintptr(c.h), uintptr(unsafe.Pointer(&failed))) {
			keep = append(keep, c)
			continue
		}
		buf := make([]uint64, (c.size+7)/8)
		if s.callBool("SteamAPI_ISteamUtils_GetAPICallResult", s.sutils, uintptr(c.h), uintptr(unsafe.Pointer(&buf[0])),
			c.size, uintptr(c.id), uintptr(unsafe.Pointer(&failed))) && failed&0xff == 0 {
			handle(c.id, uintptr(unsafe.Pointer(&buf[0])))
		} else {
			log.Printf("steam: lobby call %d failed", c.id)
			handle(c.id, 0)
		}
		runtime.KeepAlive(buf)
	}
	s.calls = keep
	for _, p := range peers {
		if p == 0 || p == s.me {
			continue
		}
		id := new([24]uint64)
		s.call("SteamAPI_SteamNetworkingIdentity_SetSteamID64", uintptr(unsafe.Pointer(id)), uintptr(p))
		s.call("SteamAPI_ISteamNetworkingMessages_AcceptSessionWithUser", s.msgs, uintptr(unsafe.Pointer(id)))
		runtime.KeepAlive(id)
	}
}

// lobbyMembers lists who is in a lobby.
func (s *steamAPI) lobbyMembers(lobby uint64) []uint64 {
	var out []uint64
	n := int(int32(s.call("SteamAPI_ISteamMatchmaking_GetNumLobbyMembers", s.mm, uintptr(lobby))))
	for i := 0; i < n && i < 64; i++ {
		out = append(out, uint64(s.call("SteamAPI_ISteamMatchmaking_GetLobbyMemberByIndex", s.mm, uintptr(lobby), uintptr(i))))
	}
	return out
}

// --- lobbies ------------------------------------------------------------------------------

// friendLobbies lists friends playing this game from inside a lobby.
func (s *steamAPI) friendLobbies(skip map[uint64]bool) []lobbyCand {
	var out []lobbyCand
	n := int(int32(s.call("SteamAPI_ISteamFriends_GetFriendCount", s.friends, friendFlagImmed)))
	for i := 0; i < n && i < 2000; i++ {
		fid := uint64(s.call("SteamAPI_ISteamFriends_GetFriendByIndex", s.friends, uintptr(i), friendFlagImmed))
		var info [3]uint64 // FriendGameInfo_t: gameID u64, ip u32, port u16, qport u16, lobby u64
		if !s.callBool("SteamAPI_ISteamFriends_GetFriendGamePlayed", s.friends, uintptr(fid), uintptr(unsafe.Pointer(&info))) {
			continue
		}
		if uint32(info[0]&0xffffff) != s.appID || info[2] == 0 || skip[info[2]] {
			continue
		}
		out = append(out, lobbyCand{friend: fid, lobby: info[2]})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].friend < out[j].friend })
	return out
}

func (s *steamAPI) lobbyData(lobby uint64, key string) string {
	k := cbytes(key)
	r := s.call("SteamAPI_ISteamMatchmaking_GetLobbyData", s.mm, uintptr(lobby), uintptr(unsafe.Pointer(&k[0])))
	runtime.KeepAlive(k)
	return cstring(r)
}

func (s *steamAPI) setLobbyData(lobby uint64, key, val string) {
	k, v := cbytes(key), cbytes(val)
	s.call("SteamAPI_ISteamMatchmaking_SetLobbyData", s.mm, uintptr(lobby), uintptr(unsafe.Pointer(&k[0])), uintptr(unsafe.Pointer(&v[0])))
	runtime.KeepAlive(k)
	runtime.KeepAlive(v)
}

func (s *steamAPI) personaName(id uint64) string {
	if id == s.me {
		return cstring(s.call("SteamAPI_ISteamFriends_GetPersonaName", s.friends))
	}
	return cstring(s.call("SteamAPI_ISteamFriends_GetFriendPersonaName", s.friends, uintptr(id)))
}

// --- the session --------------------------------------------------------------------------

func runSteam(r *run, cfg config, sendCh chan []byte) error {
	runtime.LockOSThread() // every Steam call from this one thread
	defer runtime.UnlockOSThread()
	s, err := initSteam(cfg)
	if err != nil {
		return err
	}
	if strings.TrimSpace(cfg.Name) == "" {
		cfg.Name = s.personaName(s.me)
	}
	mode := cfg.SteamHost
	if mode == "" {
		mode = "auto"
	}

	const (
		stScan = iota
		stJoining
		stClient
		stCreating
		stHost
	)
	state := stScan
	var lobby, hostID uint64
	var h *hub
	skip := map[uint64]bool{}
	scanStart := time.Now()
	hostAfter := 6*time.Second + time.Duration(rand.Intn(3000))*time.Millisecond
	var lastScan, stateSince, lastHostMsg, lastPing, lastHello time.Time
	welcomed := false

	setState := func(st int) { state, stateSince = st, time.Now() }
	hello := func() {
		lastHello = time.Now()
		s.send(hostID, mustLine(map[string]any{"t": "hello", "name": cfg.Name, "ver": ver(), "room": cfg.Room}))
	}
	leave := func(reason string) {
		if lobby != 0 {
			s.call("SteamAPI_ISteamMatchmaking_LeaveLobby", s.mm, uintptr(lobby))
		}
		if hostID != 0 && hostID != s.me {
			id := new([24]uint64)
			s.call("SteamAPI_SteamNetworkingIdentity_SetSteamID64", uintptr(unsafe.Pointer(id)), uintptr(hostID))
			s.call("SteamAPI_ISteamNetworkingMessages_CloseSessionWithUser", s.msgs, uintptr(unsafe.Pointer(id)))
		}
		lobby, hostID, h, welcomed = 0, 0, nil, false
		status("disconnected", reason)
		scanStart = time.Now()
		setState(stScan)
	}
	join := func(l uint64, why string) {
		log.Printf("steam: joining lobby %d (%s)", l, why)
		status("connecting", "Steam: joining "+why)
		lobby = l
		s.expect(s.call("SteamAPI_ISteamMatchmaking_JoinLobby", s.mm, uintptr(l)), cbLobbyEnter, 24)
		setState(stJoining)
	}
	create := func() {
		log.Printf("steam: creating a friends-only lobby")
		status("connecting", "Steam: starting a session for your friends")
		s.expect(s.call("SteamAPI_ISteamMatchmaking_CreateLobby", s.mm, lobbyFriendsOnly, 16), cbLobbyCreated, 16)
		setState(stCreating)
	}

	onCallback := func(id int32, p uintptr) {
		if p == 0 { // in-process: the call failed; the state's timeout moves on
			return
		}
		switch id {
		case cbLobbyCreated:
			res := *(*int32)(unsafe.Pointer(p))
			l := *(*uint64)(unsafe.Pointer(p + 8))
			if state != stCreating {
				return
			}
			if res != 1 || l == 0 {
				log.Printf("steam: lobby creation failed (EResult %d)", res)
				status("disconnected", fmt.Sprintf("Steam lobby creation failed (%d)", res))
				setState(stScan)
				return
			}
			lobby, hostID = l, s.me
			s.setLobbyData(l, lobbyKey, ver())
			s.setLobbyData(l, "room", cfg.Room)
			s.setLobbyData(l, "host", cfg.Name)
			h = newHub(cfg.Name, s.send, toLua)
			setState(stHost)
			log.Printf("steam: hosting lobby %d", l)
			status("hosting", "Steam: hosting; friends join automatically")
		case cbLobbyEnter:
			l := *(*uint64)(unsafe.Pointer(p))
			resp := *(*uint32)(unsafe.Pointer(p + 16))
			if state != stJoining || l != lobby {
				return
			}
			owner := uint64(s.call("SteamAPI_ISteamMatchmaking_GetLobbyOwner", s.mm, uintptr(l)))
			ver, room := s.lobbyData(l, lobbyKey), s.lobbyData(l, "room")
			if resp != 1 || ver == "" || room != cfg.Room || owner == 0 || owner == s.me {
				log.Printf("steam: lobby %d not usable (resp %d, ver %q, room %q)", l, resp, ver, room)
				skip[l] = true
				if resp == 1 {
					s.call("SteamAPI_ISteamMatchmaking_LeaveLobby", s.mm, uintptr(l))
				}
				lobby = 0
				setState(stScan)
				return
			}
			hostID, lastHostMsg, welcomed = owner, time.Now(), false
			setState(stClient)
			log.Printf("steam: joined lobby %d hosted by %s (%d)", l, s.personaName(owner), owner)
			status("connecting", "Steam: joined "+s.personaName(owner)+"'s session")
			hello()
		case cbGameLobbyJoinRequested:
			l := *(*uint64)(unsafe.Pointer(p))
			if (state == stScan || (state == stHost && h != nil && h.count() == 0)) && l != lobby {
				if state == stHost {
					s.call("SteamAPI_ISteamMatchmaking_LeaveLobby", s.mm, uintptr(lobby))
					h = nil
					status("disconnected", "switching to a friend's session")
				}
				delete(skip, l)
				join(l, "a friend's session (Steam invite)")
			}
		case cbSessionRequest:
			from := uint64(s.call("SteamAPI_SteamNetworkingIdentity_GetSteamID64", p))
			if state == stHost || (state == stClient && from == hostID) {
				s.callBool("SteamAPI_ISteamNetworkingMessages_AcceptSessionWithUser", s.msgs, p)
			}
		case cbSessionFailed:
			log.Printf("steam: a connection failed")
		}
	}

	status("connecting", "Steam: looking for a friend's session")
	log.Printf("steam: ready as %s, mode %s", cfg.Name, mode)
	tick := time.NewTicker(15 * time.Millisecond)
	defer tick.Stop()
	var lastAccept time.Time
	for {
		select {
		case <-r.stop:
			if lobby != 0 {
				s.call("SteamAPI_ISteamMatchmaking_LeaveLobby", s.mm, uintptr(lobby))
			}
			return errors.New("stopped")
		case <-tick.C:
		}
		now := time.Now()
		if inProcess {
			var peers []uint64
			if now.Sub(lastAccept) >= 500*time.Millisecond {
				lastAccept = now
				switch state {
				case stHost:
					peers = s.lobbyMembers(lobby)
				case stClient:
					peers = []uint64{hostID}
				}
			}
			s.pollInProcess(onCallback, peers)
		} else {
			s.pump(onCallback)
		}

		// Network in.
		for _, m := range s.receive() {
			switch state {
			case stHost:
				h.fromRemote(m.from, m.data, now)
			case stClient:
				if m.from != hostID {
					continue
				}
				lastHostMsg = now
				t := msgType(m.data)
				switch t {
				case "ping":
				case "needhello":
					hello()
				default:
					if t == "welcome" {
						welcomed = true
					}
					toLua(m.data)
				}
			}
		}

		// Game out.
	drain:
		for {
			select {
			case line := <-sendCh:
				switch state {
				case stHost:
					h.fromLocal(line)
				case stClient:
					if welcomed {
						s.send(hostID, line)
					}
				}
			default:
				break drain
			}
		}

		switch state {
		case stScan:
			if mode == "host" {
				create()
				break
			}
			if now.Sub(lastScan) >= 2*time.Second {
				lastScan = now
				if c := s.friendLobbies(skip); len(c) > 0 {
					join(c[0].lobby, s.personaName(c[0].friend)+"'s session")
				} else if mode == "auto" && now.Sub(scanStart) > hostAfter {
					create()
				}
			}
		case stJoining, stCreating:
			if now.Sub(stateSince) > 15*time.Second {
				log.Printf("steam: lobby step timed out")
				if state == stJoining && lobby != 0 {
					skip[lobby] = true
				}
				lobby = 0
				setState(stScan)
			}
		case stClient:
			if now.Sub(lastPing) >= hubPingEvery {
				lastPing = now
				s.send(hostID, []byte(`{"t":"ping"}`))
			}
			if !welcomed && now.Sub(lastHello) > 5*time.Second {
				hello()
			}
			if now.Sub(lastHostMsg) > hubTimeout {
				log.Printf("steam: host went silent")
				leave("the host left or the connection dropped")
			}
		case stHost:
			h.tick(now)
			// Two friends who started at the same moment both host: the one with the higher
			// Steam id gives way while nobody has joined it yet.
			if h.count() == 0 && mode == "auto" && now.Sub(lastScan) >= 5*time.Second {
				lastScan = now
				for _, c := range s.friendLobbies(map[uint64]bool{lobby: true}) {
					if c.friend < s.me { // its room is checked once joined
						log.Printf("steam: another host found, joining them instead")
						s.call("SteamAPI_ISteamMatchmaking_LeaveLobby", s.mm, uintptr(lobby))
						h = nil
						status("disconnected", "joining a friend who was already hosting")
						join(c.lobby, s.personaName(c.friend)+"'s session")
						break
					}
				}
			}
		}
	}
}

// --- steamNet (room.go) -------------------------------------------------------------------

func openSteam(cfg config) (steamNet, error) {
	s, err := initSteam(cfg)
	if err != nil {
		return nil, err
	}
	return s, nil
}

func (s *steamAPI) myID() uint64 { return s.me }

func (s *steamAPI) joinLobby(l uint64) {
	s.expect(s.call("SteamAPI_ISteamMatchmaking_JoinLobby", s.mm, uintptr(l)), cbLobbyEnter, 24)
}

func (s *steamAPI) createLobby() {
	s.expect(s.call("SteamAPI_ISteamMatchmaking_CreateLobby", s.mm, lobbyFriendsOnly, 16), cbLobbyCreated, 16)
}

func (s *steamAPI) leaveLobby(l uint64) {
	s.call("SteamAPI_ISteamMatchmaking_LeaveLobby", s.mm, uintptr(l))
}

func (s *steamAPI) closeSession(id uint64) {
	ident := new([24]uint64)
	s.call("SteamAPI_SteamNetworkingIdentity_SetSteamID64", uintptr(unsafe.Pointer(ident)), uintptr(id))
	s.call("SteamAPI_ISteamNetworkingMessages_CloseSessionWithUser", s.msgs, uintptr(unsafe.Pointer(ident)))
	runtime.KeepAlive(ident)
}

func (s *steamAPI) lobbyOwner(l uint64) uint64 {
	return uint64(s.call("SteamAPI_ISteamMatchmaking_GetLobbyOwner", s.mm, uintptr(l)))
}

func (s *steamAPI) events(peers []uint64, hosting bool) []steamEvent {
	var out []steamEvent
	handle := func(id int32, p uintptr) {
		if p == 0 { // in-process: the call failed
			if id == cbLobbyCreated {
				out = append(out, steamEvent{kind: evLobbyCreated})
			}
			return
		}
		switch id {
		case cbLobbyCreated:
			res := *(*int32)(unsafe.Pointer(p))
			l := *(*uint64)(unsafe.Pointer(p + 8))
			out = append(out, steamEvent{kind: evLobbyCreated, lobby: l, ok: res == 1 && l != 0})
		case cbLobbyEnter:
			l := *(*uint64)(unsafe.Pointer(p))
			resp := *(*uint32)(unsafe.Pointer(p + 16))
			out = append(out, steamEvent{kind: evLobbyEntered, lobby: l, ok: resp == 1})
		case cbGameLobbyJoinRequested:
			out = append(out, steamEvent{kind: evLobbyInvite, lobby: *(*uint64)(unsafe.Pointer(p))})
		case cbSessionRequest:
			from := uint64(s.call("SteamAPI_SteamNetworkingIdentity_GetSteamID64", p))
			ok := hosting
			for _, q := range peers {
				ok = ok || q == from
			}
			if ok {
				s.callBool("SteamAPI_ISteamNetworkingMessages_AcceptSessionWithUser", s.msgs, p)
			}
		case cbSessionFailed:
			log.Printf("steam: a connection failed")
		}
	}
	if inProcess {
		s.pollInProcess(handle, peers)
	} else {
		s.pump(handle)
	}
	return out
}
