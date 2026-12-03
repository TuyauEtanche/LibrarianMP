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
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"sort"
	"strconv"
	"strings"
	"syscall"
	"unsafe"
)

const (
	defaultAppID = 4197610 // Librarian: Tidy Up the Arcane Library!

	cbGameLobbyJoinRequested = 333
	cbLobbyEnter             = 504
	cbLobbyCreated           = 513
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
	s.pipe = s.call("SteamAPI_GetHSteamPipe")
	s.user = s.call("SteamAPI_SteamUser_v021")
	s.friends = s.call("SteamAPI_SteamFriends_v017")
	s.mm = s.call("SteamAPI_SteamMatchmaking_v009")
	s.msgs = s.call("SteamAPI_SteamNetworkingMessages_SteamAPI_v002")
	s.utils = s.call("SteamAPI_SteamNetworkingUtils_SteamAPI_v004")
	s.sutils = s.call("SteamAPI_SteamUtils_v010")
	if s.user == 0 || s.friends == 0 || s.mm == 0 || s.msgs == 0 || s.utils == 0 || s.sutils == 0 {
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

// expect records a lobby call whose result pollInProcess collects.
func (s *steamAPI) expect(h uintptr, id int32, size uintptr) {
	if h != 0 {
		s.calls = append(s.calls, pendingCall{h: uint64(h), id: id, size: size})
	}
}

// pollInProcess stands in for Steam's callback dispatch, which must never run inside the game
// (it would take the game's callbacks): it collects finished lobby calls and accepts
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
		if p == 0 { // the call failed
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
	s.pollInProcess(handle, peers)
	return out
}
