package main

// link: the sequenced link between two bridges (the host and one player).
//
// Game traffic between two bridges can travel by two routes, Steam networking or the relay
// server, and the player can move between them at any time. The link makes that invisible to the
// hub and the game: every line gets a sequence number, the receiver acknowledges what it has,
// and the sender keeps what is not yet acknowledged. Moving to another route is a handshake
// that says how much each side has received, and the rest is sent again over the new route:
// nothing is lost and nothing arrives twice. The same handshake resumes a link after a route
// has dropped.
//
// Every line is JSON. Frames (the "a" field of each one carries the sender's received count):
//
//	{"t":"f","q":N,"a":A,"d":<one hub line>}   data, sequence N
//	{"t":"ak","a":A}                           acknowledgement and keep-alive (not sequenced)
//	{"t":"rq","a":A}                           "I am missing something after A": send it again
//	{"t":"lo","a":A,"id":"<key>","tok":..,"res":bool}   open (or switch to) the route it arrives on;
//	                                           tok is the one-time token of a new session, res says
//	                                           the sender keeps an earlier session's state
//	{"t":"lk","a":A}                           open accepted
//	{"t":"lx","why":..}                        open refused (a reason code)
//
// A route is one of routeSteam and routeRelay. The owner of the link (room.go) says which routes
// can be used now (usable) and puts lines on them (send); the link decides which one carries the
// traffic.

import (
	"encoding/json"
	"fmt"
	"log"
	"time"
)

type routeID int

const (
	routeSteam routeID = iota
	routeRelay
	nRoutes
)

func (r routeID) String() string {
	if r == routeSteam {
		return "steam"
	}
	return "relay"
}

const (
	linkKeepEvery   = 5 * time.Second        // keep-alive on the route in use
	linkAckEvery    = 500 * time.Millisecond // how soon received data is acknowledged
	linkFailAfter   = 8 * time.Second        // the route in use is silent this long: try the other
	linkOpenWait    = 5 * time.Second        // a first route gets this long before the second is tried
	linkOpenRetry   = 2 * time.Second        // an open that is not answered is sent again
	linkFirstRetry  = 400 * time.Millisecond // ... sooner for the first open of a session
	linkProbeGap    = 5 * time.Second        // "prefer Steam": how often Steam is checked while on the relay
	linkProbeLoss   = 12 * time.Second       // ... Steam is called down after this long without an answer
	linkStableFor   = 30 * time.Second       // ... and the link goes back only after Steam answered this long
	linkRefuseWait  = 30 * time.Second       // a route the peer refused is left alone this long
	linkGapEvery    = time.Second
	linkResendWait  = 1500 * time.Millisecond // nothing acknowledged this long: send the oldest lines again
	linkResendMax   = 512                     // ... at most this many at a time
	linkResendBurst = 2048                    // a route change or a request sends at most this many
	linkMaxFrames   = 16384
	linkMaxBytes    = 8 << 20
)

// route preferences (config "route", Mod Settings → Connection)
const (
	prefAuto  = "auto"  // Steam first, the relay when Steam does not work; stays where it works
	prefSteam = "steam" // Prefer Steam: the same, and goes back to Steam once it has worked for linkStableFor
	prefRelay = "relay" // Relay only: Steam is never used for game traffic
)

func normPref(s string) string {
	switch s {
	case prefSteam, prefRelay:
		return s
	}
	return prefAuto
}

type frame struct {
	T   string          `json:"t"`
	Q   uint64          `json:"q,omitempty"`
	A   uint64          `json:"a,omitempty"`
	D   json.RawMessage `json:"d,omitempty"`
	ID  string          `json:"id,omitempty"`
	Tok string          `json:"tok,omitempty"`
	Res bool            `json:"res,omitempty"`
	Why string          `json:"why,omitempty"`
	Reg bool            `json:"reg,omitempty"` // lo only: record this route (the relay came back); do not move the traffic to it
}

type sentFrame struct {
	seq  uint64
	line []byte
}

type link struct {
	key  uint64 // the player's id (Steam id; see room.go)
	name string // for logs

	// Provided by the owner.
	send    func(r routeID, line []byte) // put a line on a route to the peer
	deliver func(line []byte)            // an in-order line from the peer
	usable  func(r routeID) bool         // can the route be used right now
	closed  func(r routeID)              // the route is no longer used (Steam: close the session)

	pref      string // prefAuto, prefSteam or prefRelay (the host side always uses prefAuto)
	initiator bool   // this side opens the first route (the player), the other waits (the host)
	tok       string // the one-time token sent with the first open

	nextSeq      uint64
	unacked      []sentFrame
	unackedBytes int
	lostUpTo     uint64 // lines up to this sequence were dropped from a full buffer

	recvSeq uint64
	ackDue  bool

	lastProgress time.Time // when the peer last acknowledged something new (or the buffer was empty)
	lastResend   time.Time

	active      routeID
	hasActive   bool
	activeSince time.Time
	lastRx      [nRoutes]time.Time
	lastSend    time.Time
	lastAck     time.Time
	lastGapRq   time.Time
	lastOpen    [nRoutes]time.Time
	pending     [nRoutes]time.Time // when an open we sent was last unanswered since (zero: none)
	refused     [nRoutes]time.Time
	// The peer asked to move to this route ("lo"); we answered and move once a line from the peer
	// arrives on it, which shows it got the answer. Until then the old route keeps the traffic,
	// so a route that only works one way cannot take the link away from one that works.
	peerSwitch    routeID
	hasPeerSwitch bool
	created       time.Time
	// After the relay restarted: the player was introduced again and holds a new one-time token. The
	// host needs it to recognise the player on the relay's new connection; it goes out with the
	// next open over the relay (or, while another route carries the traffic, a registration).
	relayTok string
	lastReg  time.Time

	lastProbe  time.Time // "prefer Steam": when Steam was last asked whether it works
	steamGood  time.Time // ... since when Steam has been answering (zero: not now)
	forceSteam time.Time // ... the player just chose Prefer Steam: switch at once if it works, until this time
	broken     string    // why the link can no longer continue ("" while it can)
}

func newLink(key uint64, name string, now time.Time) *link {
	return &link{key: key, name: name, pref: prefAuto, nextSeq: 1, created: now, lastSend: now}
}

func (l *link) logf(format string, a ...any) {
	log.Printf("link %s: %s", l.name, fmt.Sprintf(format, a...))
}

// setPref changes the player's route setting; the link moves to the route it now calls for at its
// next tick ("prefer Steam" looks at Steam again at once).
func (l *link) setPref(p string, now time.Time) {
	p = normPref(p)
	if p == l.pref {
		return
	}
	l.pref = p
	l.refused[routeSteam] = time.Time{}
	if p == prefSteam { // asked for by the player: no 30 s wait, just try Steam for a few seconds
		l.lastOpen[routeSteam] = time.Time{}
		l.forceSteam = now.Add(linkOpenWait)
	}
}

// allowed: the route can be used now and the player's choice does not exclude it.
func (l *link) allowed(r routeID, now time.Time) bool {
	if l.pref == prefRelay && r == routeSteam {
		return false
	}
	if t := l.refused[r]; !t.IsZero() && now.Sub(t) < linkRefuseWait {
		return false
	}
	return l.usable(r)
}

// --- sending --------------------------------------------------------------------------------

func (l *link) frameLine(f sentFrame) []byte {
	return []byte(fmt.Sprintf(`{"t":"f","q":%d,"a":%d,"d":%s}`, f.seq, l.recvSeq, f.line))
}

func (l *link) ctl(t string) []byte {
	return []byte(fmt.Sprintf(`{"t":%q,"a":%d}`, t, l.recvSeq))
}

func (l *link) putOn(r routeID, line []byte, now time.Time) {
	l.send(r, line)
	if l.hasActive && r == l.active {
		l.lastSend = now
	}
}

// sendLine queues one hub line for the peer. A ping is only a keep-alive.
func (l *link) sendLine(line []byte, now time.Time) {
	if string(line) == `{"t":"ping"}` {
		if l.hasActive {
			l.putOn(l.active, l.ctl("ak"), now)
			l.lastAck, l.ackDue = now, false
		}
		return
	}
	if len(l.unacked) == 0 {
		l.lastProgress = now // the resend timer counts from the first line waiting
	}
	f := sentFrame{seq: l.nextSeq, line: append([]byte(nil), line...)}
	l.nextSeq++
	l.unacked = append(l.unacked, f)
	l.unackedBytes += len(f.line)
	for len(l.unacked) > linkMaxFrames || l.unackedBytes > linkMaxBytes {
		l.lostUpTo = l.unacked[0].seq
		l.unackedBytes -= len(l.unacked[0].line)
		l.unacked = l.unacked[1:]
	}
	if l.hasActive {
		l.putOn(l.active, l.frameLine(f), now)
		l.ackDue = false // the frame carried the acknowledgement
	}
}

// ackUpTo drops what the peer has received.
func (l *link) ackUpTo(a uint64, now time.Time) {
	n := 0
	for n < len(l.unacked) && l.unacked[n].seq <= a {
		l.unackedBytes -= len(l.unacked[n].line)
		n++
	}
	if n > 0 {
		l.lastProgress = now
	}
	l.unacked = l.unacked[n:]
}

// resend puts the unacknowledged lines on the route in use, in order: the oldest linkResendBurst
// of them, so a long backlog does not overflow the relay's queues (what follows comes when the
// peer asks for it or the resend timer runs).
func (l *link) resend(now time.Time) { l.resendUpTo(linkResendBurst, now) }

func (l *link) resendUpTo(max int, now time.Time) {
	if !l.hasActive {
		return
	}
	l.lastResend = now
	for i, f := range l.unacked {
		if i >= max {
			break
		}
		l.putOn(l.active, l.frameLine(f), now)
	}
}

// --- receiving ------------------------------------------------------------------------------

// receive handles one line that arrived over route r from the peer.
func (l *link) receive(r routeID, raw []byte, now time.Time) {
	var m frame
	if json.Unmarshal(raw, &m) != nil {
		return
	}
	l.lastRx[r] = now
	if l.hasPeerSwitch && r == l.peerSwitch && l.hasActive && r != l.active && (m.T == "f" || m.T == "ak" || m.T == "rq") {
		l.setActive(r, now) // the peer has moved: follow it
		l.resend(now)
	}
	switch m.T {
	case "f", "ak", "rq", "lo", "lk":
		if m.A > 0 {
			l.ackUpTo(m.A, now)
		}
		if l.lostUpTo > 0 && m.A < l.lostUpTo && m.T != "lo" && m.T != "lk" {
			// lines the peer still needs were dropped from a full buffer: this session cannot
			// go on (the player joins again)
			l.send(r, []byte(`{"t":"lx","why":"gap"}`))
			l.broken = "gap"
			return
		}
	}
	switch m.T {
	case "pg": // "does Steam work?": answered on the route it came by, whatever the link is using
		if l.usable(r) {
			l.send(r, []byte(`{"t":"po"}`))
		}
	case "po":
		if r == routeSteam && l.steamGood.IsZero() {
			l.steamGood = now
		}
	case "f":
		switch {
		case m.Q == l.recvSeq+1:
			l.recvSeq = m.Q
			l.ackDue = true
			l.deliver(m.D)
		case m.Q <= l.recvSeq:
			l.ackDue = true // a copy: the peer did not see our acknowledgement
		default:
			if now.Sub(l.lastGapRq) >= linkGapEvery {
				l.lastGapRq = now
				l.putOn(r, l.ctl("rq"), now)
			}
		}
	case "rq":
		l.resend(now)
	case "lo":
		if !l.usable(r) {
			l.send(r, []byte(`{"t":"lx","why":"route_off"}`))
			return
		}
		if m.A < l.lostUpTo {
			l.send(r, []byte(`{"t":"lx","why":"gap"}`))
			l.broken = "gap"
			return
		}
		if l.hasActive && l.active != r {
			l.peerSwitch, l.hasPeerSwitch = r, true
			l.send(r, l.ctl("lk"))
			return
		}
		if m.Reg {
			l.send(r, l.ctl("lk"))
			return
		}
		l.setActive(r, now)
		l.send(r, l.ctl("lk"))
		l.resend(now)
	case "lk":
		if l.relayTok != "" && r == routeRelay && l.hasActive && l.active != routeRelay && l.pending[r].IsZero() {
			l.relayTok = "" // registered
			return
		}
		if !l.hasActive || !l.pending[r].IsZero() {
			if m.A < l.lostUpTo {
				l.broken = "gap"
				return
			}
			l.setActive(r, now)
			l.putOn(r, l.ctl("ak"), now) // tells the peer we are here now
			l.lastAck, l.ackDue = now, false
			l.resend(now)
		}
	case "lx":
		l.logf("%s route refused: %s", r, m.Why)
		l.pending[r] = time.Time{}
		switch m.Why {
		case "nosession", "token", "full", "banned", "password", "gap":
			l.broken = m.Why
		default:
			l.refused[r] = now
		}
	}
}

// setActive makes r the route that carries the traffic (from now on) and lets go of the other.
func (l *link) setActive(r routeID, now time.Time) {
	for i := range l.pending {
		l.pending[i] = time.Time{}
	}
	l.hasPeerSwitch = false
	if r == routeRelay {
		l.relayTok = ""
	}
	if l.hasActive && l.active == r {
		return
	}
	old, had := l.active, l.hasActive
	l.active, l.hasActive, l.activeSince = r, true, now
	l.lastSend = now
	if had {
		l.logf("route %s -> %s", old, r)
		if l.closed != nil {
			l.closed(old)
		}
	} else {
		l.logf("route %s", r)
	}
}

// --- opening and switching --------------------------------------------------------------------

// tryOpen sends an open over r (again after linkOpenRetry while unanswered).
func (l *link) tryOpen(r routeID, now time.Time) {
	retry := linkOpenRetry
	if !l.hasActive {
		retry = linkFirstRetry // a new session: the host may need a moment to expect us
	}
	if !l.lastOpen[r].IsZero() && now.Sub(l.lastOpen[r]) < retry {
		return
	}
	l.lastOpen[r] = now
	if l.pending[r].IsZero() {
		l.pending[r] = now
	}
	m := frame{T: "lo", A: l.recvSeq, ID: fmt.Sprint(l.key)}
	if r == routeRelay && l.relayTok != "" {
		m.Tok, m.Res = l.relayTok, true
	} else if !l.hasActive && l.nextSeq == 1 && l.recvSeq == 0 {
		m.Tok = l.tok // the first open of a new session brings the token
	} else {
		m.Res = true // later opens continue the session
	}
	b, _ := json.Marshal(m)
	l.send(r, b)
}

func (l *link) other(r routeID) routeID { return 1 - r }

// register tells the host about the relay route again (new relay id, new token) while another
// route carries the traffic; the host answers with lk and nothing moves.
func (l *link) register(now time.Time) {
	if !l.lastReg.IsZero() && now.Sub(l.lastReg) < linkOpenRetry {
		return
	}
	l.lastReg = now
	b, _ := json.Marshal(frame{T: "lo", A: l.recvSeq, ID: fmt.Sprint(l.key), Tok: l.relayTok, Res: true, Reg: true})
	l.send(routeRelay, b)
}

// tick keeps the link going: acknowledgements, keep-alives, the first open and route changes.
func (l *link) tick(now time.Time) {
	if l.broken != "" {
		return
	}
	if l.hasActive {
		if now.Sub(l.lastSend) >= linkKeepEvery || (l.ackDue && now.Sub(l.lastAck) >= linkAckEvery) {
			l.putOn(l.active, l.ctl("ak"), now)
			l.lastAck, l.ackDue = now, false
		}
		// Lines the peer has not acknowledged for a while were lost (a route that failed in one
		// direction, or the last lines before a quiet spell): send the oldest again.
		if len(l.unacked) > 0 && now.Sub(l.lastProgress) >= linkResendWait && now.Sub(l.lastResend) >= linkResendWait {
			l.resendUpTo(linkResendMax, now)
		}
	}
	if !l.hasActive {
		if !l.initiator {
			return
		}
		st, rl := l.allowed(routeSteam, now), l.allowed(routeRelay, now)
		if st {
			l.tryOpen(routeSteam, now)
		}
		if rl && (!st || now.Sub(l.created) >= linkOpenWait) {
			l.tryOpen(routeRelay, now)
		}
		return
	}
	a, o := l.active, l.other(l.active)
	if !(l.pref == prefSteam && a == routeRelay) {
		l.steamGood = time.Time{}
	}
	if l.relayTok != "" && a != routeRelay && l.allowed(routeRelay, now) {
		l.register(now)
	}
	switch {
	case l.relayTok != "" && a == routeRelay && l.allowed(routeRelay, now):
		l.tryOpen(routeRelay, now) // the relay is back: take the new token to the host
	case !l.allowed(a, now) && l.allowed(o, now):
		l.tryOpen(o, now) // the route in use is no longer allowed or usable
	case now.Sub(l.lastRx[a]) > linkFailAfter && now.Sub(l.activeSince) > linkFailAfter && l.allowed(o, now):
		l.tryOpen(o, now) // the route in use has gone silent
	case l.pref == prefSteam && a == routeRelay && l.allowed(routeSteam, now):
		l.watchSteam(now)
	}
}

// watchSteam ("prefer Steam", on the relay): asks Steam every few seconds whether it works and
// goes back to it only after it has answered for linkStableFor without a break, so a Steam that
// comes and goes does not pull the link back and forth. Choosing Prefer Steam in the settings
// skips the wait.
func (l *link) watchSteam(now time.Time) {
	if now.Before(l.forceSteam) {
		l.tryOpen(routeSteam, now)
		return
	}
	if now.Sub(l.lastProbe) >= linkProbeGap {
		l.lastProbe = now
		l.send(routeSteam, []byte(`{"t":"pg"}`))
	}
	if !l.steamGood.IsZero() && now.Sub(l.lastRx[routeSteam]) > linkProbeLoss {
		l.steamGood = time.Time{} // Steam stopped answering: the clock starts again
	}
	if !l.steamGood.IsZero() && now.Sub(l.steamGood) >= linkStableFor {
		l.tryOpen(routeSteam, now)
	}
}

// opened reports whether a route is carrying traffic.
func (l *link) opened() bool { return l.hasActive }

// lastAnyRx is when anything last arrived from the peer on either route (the link's creation
// when nothing has).
func (l *link) lastAnyRx() time.Time {
	t := l.created
	for _, x := range l.lastRx {
		if x.After(t) {
			t = x
		}
	}
	return t
}
