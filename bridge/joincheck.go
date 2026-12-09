package main

import "crypto/subtle"

// atCapacity: another participant would exceed the effective capacity. count is the players the
// host already has besides itself, so the host is counted here (plan 9.1: capacity 4 = host + 3).
func atCapacity(count, capacity int) bool { return count+1 >= capacity }

// joinCheck is what the host knows when the relay asks it about a joining player.
type joinCheck struct {
	key, me   uint64 // the joiner's pid and the host's own
	build     string // the joiner's game build and the host's
	myBuild   string
	known     bool // a member with this pid exists
	live      bool // ... and its relay connection is up, so it has not genuinely disconnected
	accepting bool
	private   bool
	withCode  bool
	count     int // players besides the host
	capacity  int // the effective capacity
	locked    bool
	pass      string
	lobbyPass string
}

// joinReason says why the host refuses a join ("" = let it in). A pid that is already in use by a
// live connection is never taken over: only a member whose connection is gone can come back.
func joinReason(c joinCheck) string {
	switch {
	case c.key == 0:
		return "refused"
	case c.key == c.me:
		return "duplicate_id"
	case !buildsMatch(c.build, c.myBuild):
		return "game_build"
	case c.known && c.live:
		return "duplicate_id"
	case c.known: // coming back
		return ""
	case !c.accepting:
		return "closed"
	case c.private && !c.withCode:
		return "bad_code" // the relay checks it too: the host decides every join
	case atCapacity(c.count, c.capacity):
		return "full"
	case c.locked && subtle.ConstantTimeCompare([]byte(c.pass), []byte(c.lobbyPass)) != 1:
		return "password"
	}
	return ""
}
