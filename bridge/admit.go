package main

// admit: who may open a link to the host. A player who found the game through the relay's lobby
// list is introduced by the relay: the host gets a one-time token (join_peer) and the player gets
// the same token (join_result). The player's first open must bring that token, from the relay
// connection the relay announced, so the token cannot be used from another connection.

import (
	"crypto/subtle"
	"time"
)

const admitTokenLife = 60 * time.Second

type pendingJoin struct {
	key     uint64
	relayID int // the player's id on the relay
	tok     string
	name    string
	expires time.Time
}

// A player the host said yes to (join_ans) holds a seat from then on, though it is not a hub peer
// until its link opens and it says hello: two joins decided before either has a link must not both
// take the last seat (plan 9.1). askLife outlasts the relay's join wait.
const askLife = 30 * time.Second

type admission struct {
	pend  map[uint64]*pendingJoin
	asked map[uint64]time.Time // pid -> when the seat it was promised lapses
}

func newAdmission() *admission {
	return &admission{pend: map[uint64]*pendingJoin{}, asked: map[uint64]time.Time{}}
}

// reserve holds a seat for a player the host just accepted.
func (a *admission) reserve(key uint64, now time.Time) { a.asked[key] = now.Add(askLife) }

// release gives a reserved seat back (the join was not completed).
func (a *admission) release(key uint64) { delete(a.asked, key) }

// held counts the players promised a seat that are not members yet, leaving out except (the one
// being decided) and the keys isMember reports.
func (a *admission) held(isMember func(uint64) bool, except uint64, now time.Time) int {
	seen := map[uint64]bool{}
	for k, p := range a.pend {
		if k != except && !isMember(k) && !now.After(p.expires) {
			seen[k] = true
		}
	}
	for k, until := range a.asked {
		if k != except && !isMember(k) && !now.After(until) {
			seen[k] = true
		}
	}
	return len(seen)
}

func (a *admission) add(key uint64, relayID int, tok, name string, now time.Time) {
	a.pend[key] = &pendingJoin{key: key, relayID: relayID, tok: tok, name: name, expires: now.Add(admitTokenLife)}
	delete(a.asked, key) // the introduction arrived: the pending entry holds the seat now
}

// take checks an open that brings a token and uses the token up. relayFrom is the relay id the
// open came through. The reason is "" when the open may go on, "unknown" when the
// host has no introduction for this player (yet: the player's first open can overtake the relay's
// message to the host, so the host stays silent and the player asks again) and "token" when the
// token is wrong or too old.
func (a *admission) take(key uint64, tok string, relayFrom int, now time.Time) (*pendingJoin, string) {
	pj := a.pend[key]
	if pj == nil {
		return nil, "unknown"
	}
	if now.After(pj.expires) {
		delete(a.pend, key)
		return nil, "token"
	}
	if subtle.ConstantTimeCompare([]byte(tok), []byte(pj.tok)) != 1 || relayFrom != pj.relayID {
		return nil, "token" // the token stays valid for the real player
	}
	delete(a.pend, key)
	return pj, ""
}

func (a *admission) expire(now time.Time) {
	for k, until := range a.asked {
		if now.After(until) {
			delete(a.asked, k)
		}
	}
	for k, p := range a.pend {
		if now.After(p.expires) {
			delete(a.pend, k)
		}
	}
}
