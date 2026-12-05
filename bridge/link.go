package main

// link: the sequenced link between two bridges (the host and one player), carried by the relay.
//
// Every line gets a sequence number, the receiver acknowledges what it has, and the sender keeps
// what is not yet acknowledged, so the hub and the game never see a line lost or twice. Opening is
// a handshake that says how much each side has received, and the rest is sent again: the same
// handshake resumes the link after the relay restarted (the player brings the relay's new token).
//
// Every line is JSON. Frames (the "a" field of each one carries the sender's received count):
//
//	{"t":"f","q":N,"a":A,"d":<one hub line>}   data, sequence N
//	{"t":"ak","a":A}                           acknowledgement and keep-alive (not sequenced)
//	{"t":"rq","a":A,"m":[..]}                  "I am missing these lines (I hold some after them)":
//	                                           send those again (no m: the oldest unacknowledged)
//	{"t":"lo","a":A,"id":"<key>","tok":..,"res":bool}   open; tok is the one-time token of a new
//	                                           session (or the relay's new one after a restart),
//	                                           res says the sender keeps an earlier session's state
//	{"t":"lk","a":A}                           open accepted
//	{"t":"lx","why":..}                        open refused (a reason code)
//
// The owner of the link (room.go) says whether the relay can carry it now (usable) and puts lines
// on it (send).

import (
	"encoding/json"
	"fmt"
	"log"
	"time"
)

const (
	linkKeepEvery   = 5 * time.Second        // keep-alive
	linkAckEvery    = 500 * time.Millisecond // how soon received data is acknowledged
	linkOpenRetry   = 2 * time.Second        // an open that is not answered is sent again
	linkFirstRetry  = 400 * time.Millisecond // ... sooner for the first open of a session
	linkRefuseWait  = 30 * time.Second       // after a refusal (other than a final one), wait this long
	linkGapEvery    = time.Second
	linkResendWait  = 1500 * time.Millisecond // nothing acknowledged this long: send the oldest lines again
	linkResendCap   = 12 * time.Second        // ... waiting twice as long each time it brings no progress
	linkResendMax   = 64                      // ... at most this many at a time (also for a gap request)
	linkResendBurst = 2048                    // an open (or a resumed one) sends at most this many
	linkMaxFrames   = 16384
	linkMaxBytes    = 8 << 20
)

type frame struct {
	T   string          `json:"t"`
	Q   uint64          `json:"q,omitempty"`
	A   uint64          `json:"a,omitempty"`
	D   json.RawMessage `json:"d,omitempty"`
	ID  string          `json:"id,omitempty"`
	Tok string          `json:"tok,omitempty"`
	Res bool            `json:"res,omitempty"`
	Why string          `json:"why,omitempty"`
	M   []uint64        `json:"m,omitempty"`
}

type sentFrame struct {
	seq  uint64
	line []byte
	at   time.Time // first sent (for the health line's delivery time)
}

type link struct {
	key  uint64 // the player's id (see room.go)
	name string // for logs

	// Provided by the owner.
	send    func(line []byte) // put a line on the relay to the peer
	deliver func(line []byte) // an in-order line from the peer
	usable  func() bool       // can the relay carry the link right now

	initiator bool   // this side opens the link (the player), the other waits (the host)
	tok       string // the one-time token sent with the first open

	nextSeq      uint64
	unacked      []sentFrame
	unackedBytes int
	lostUpTo     uint64 // lines up to this sequence were dropped from a full buffer

	recvSeq uint64
	ackDue  bool
	// Lines that arrived after a gap, kept until the gap is filled. Without them one lost line
	// cost everything sent after it, and the sender sent its whole backlog again each time:
	// under a steady stream (a stack of carried books) that grew into a flood (0.3.48).
	ooo      map[uint64][]byte
	oooBytes int

	lastProgress time.Time // when the peer last acknowledged something new (or the buffer was empty)
	lastResend   time.Time
	resendWait   time.Duration // the resend timer's current wait (linkResendWait, doubling to linkResendCap)

	open      bool // the handshake is done: data flows
	openSince time.Time
	lastRx    time.Time
	lastSend  time.Time
	lastAck   time.Time
	lastGapRq time.Time
	lastOpen  time.Time
	pending   time.Time // when an open we sent was last unanswered since (zero: none)
	refused   time.Time
	created   time.Time
	// After the relay restarted: the player was introduced again and holds a new one-time token. The
	// host needs it to recognise the player on the relay's new connection; it goes out with the
	// next open.
	relayTok string
	broken   string // why the link can no longer continue ("" while it can)

	// For the health line (bridge.log, once a minute; reset by health()).
	stIn, stOut, stResent, stRq, stAckN int
	ackSum, ackMax                      time.Duration // time from a line's first send to its acknowledgement
}

func newLink(key uint64, name string, now time.Time) *link {
	return &link{key: key, name: name, nextSeq: 1, created: now, lastSend: now, resendWait: linkResendWait}
}

func (l *link) logf(format string, a ...any) {
	log.Printf("link %s: %s", l.name, fmt.Sprintf(format, a...))
}

// allowed: the relay can carry the link now and the peer has not just refused it.
func (l *link) allowed(now time.Time) bool {
	if !l.refused.IsZero() && now.Sub(l.refused) < linkRefuseWait {
		return false
	}
	return l.usable()
}

// --- sending --------------------------------------------------------------------------------

func (l *link) frameLine(f sentFrame) []byte {
	return []byte(fmt.Sprintf(`{"t":"f","q":%d,"a":%d,"d":%s}`, f.seq, l.recvSeq, f.line))
}

func (l *link) ctl(t string) []byte {
	return []byte(fmt.Sprintf(`{"t":%q,"a":%d}`, t, l.recvSeq))
}

func (l *link) putOn(line []byte, now time.Time) {
	l.send(line)
	l.lastSend = now
}

// sendLine queues one hub line for the peer. A ping is only a keep-alive.
func (l *link) sendLine(line []byte, now time.Time) {
	if string(line) == `{"t":"ping"}` {
		if l.open {
			l.putOn(l.ctl("ak"), now)
			l.lastAck, l.ackDue = now, false
		}
		return
	}
	if len(l.unacked) == 0 {
		l.lastProgress = now // the resend timer counts from the first line waiting
	}
	f := sentFrame{seq: l.nextSeq, line: append([]byte(nil), line...), at: now}
	l.nextSeq++
	l.stOut++
	l.unacked = append(l.unacked, f)
	l.unackedBytes += len(f.line)
	for len(l.unacked) > linkMaxFrames || l.unackedBytes > linkMaxBytes {
		l.lostUpTo = l.unacked[0].seq
		l.unackedBytes -= len(l.unacked[0].line)
		l.unacked = l.unacked[1:]
	}
	if l.open {
		l.putOn(l.frameLine(f), now)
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
		l.resendWait = linkResendWait
		if at := l.unacked[n-1].at; !at.IsZero() {
			d := now.Sub(at)
			l.ackSum += d
			l.stAckN++
			if d > l.ackMax {
				l.ackMax = d
			}
		}
	}
	l.unacked = l.unacked[n:]
}

// resend puts the unacknowledged lines on the relay after an open, in order: the oldest
// linkResendBurst of them, so a long backlog does not overflow the relay's queues (what follows
// comes when the peer asks for it or the resend timer runs).
func (l *link) resend(now time.Time) { l.resendUpTo(linkResendBurst, now) }

// resendUpTo sends again, oldest first, at most max unacknowledged lines.
func (l *link) resendUpTo(max int, now time.Time) {
	if !l.open {
		return
	}
	l.lastResend = now
	n := 0
	for _, f := range l.unacked {
		if n >= max {
			break
		}
		l.putOn(l.frameLine(f), now)
		n++
	}
	l.stResent += n
}

// resendSeqs sends again the listed lines the peer is missing (at most linkResendMax).
func (l *link) resendSeqs(seqs []uint64, now time.Time) {
	if !l.open || len(l.unacked) == 0 {
		return
	}
	l.lastResend = now
	first := l.unacked[0].seq // unacked holds consecutive sequence numbers
	for i, q := range seqs {
		if i >= linkResendMax {
			break
		}
		if q >= first && q-first < uint64(len(l.unacked)) {
			l.putOn(l.frameLine(l.unacked[q-first]), now)
			l.stResent++
		}
	}
}

// gapRequest asks the peer for the lines missing between what was delivered and the last line held.
func (l *link) gapRequest(now time.Time) {
	top := uint64(0)
	for q := range l.ooo {
		if q > top {
			top = q
		}
	}
	var miss []uint64
	for q := l.recvSeq + 1; q < top && len(miss) < linkResendMax; q++ {
		if _, ok := l.ooo[q]; !ok {
			miss = append(miss, q)
		}
	}
	l.lastGapRq = now
	l.stRq++
	b, _ := json.Marshal(frame{T: "rq", A: l.recvSeq, M: miss})
	l.putOn(b, now)
}

// --- receiving ------------------------------------------------------------------------------

// receive handles one line that arrived from the peer.
func (l *link) receive(raw []byte, now time.Time) {
	var m frame
	if json.Unmarshal(raw, &m) != nil {
		return
	}
	l.lastRx = now
	switch m.T {
	case "f", "ak", "rq", "lo", "lk":
		if m.A > 0 {
			l.ackUpTo(m.A, now)
		}
		if l.lostUpTo > 0 && m.A < l.lostUpTo && m.T != "lo" && m.T != "lk" {
			// lines the peer still needs were dropped from a full buffer: this session cannot
			// go on (the player joins again)
			l.send([]byte(`{"t":"lx","why":"gap"}`))
			l.broken = "gap"
			return
		}
	}
	switch m.T {
	case "f":
		switch {
		case m.Q == l.recvSeq+1:
			l.recvSeq = m.Q
			l.ackDue = true
			l.stIn++
			l.deliver(m.D)
			for { // lines held after the gap that is now filled
				d, ok := l.ooo[l.recvSeq+1]
				if !ok {
					break
				}
				delete(l.ooo, l.recvSeq+1)
				l.oooBytes -= len(d)
				l.recvSeq++
				l.stIn++
				l.deliver(d)
			}
		case m.Q <= l.recvSeq:
			l.ackDue = true // a copy: the peer did not see our acknowledgement
		default:
			if _, held := l.ooo[m.Q]; !held && len(l.ooo) < linkMaxFrames && l.oooBytes+len(m.D) <= linkMaxBytes {
				if l.ooo == nil {
					l.ooo = map[uint64][]byte{}
				}
				l.ooo[m.Q] = append([]byte(nil), m.D...)
				l.oooBytes += len(m.D)
			}
			if now.Sub(l.lastGapRq) >= linkGapEvery {
				l.gapRequest(now)
			}
		}
	case "rq":
		// Only what is missing, a little at a time: a lost line must not bring back everything
		// sent after it (the peer holds those). Requests come at most once a second.
		if len(m.M) > 0 {
			l.resendSeqs(m.M, now)
		} else {
			l.resendUpTo(linkResendMax, now)
		}
	case "lo":
		if !l.usable() {
			l.send([]byte(`{"t":"lx","why":"route_off"}`))
			return
		}
		if m.A < l.lostUpTo {
			l.send([]byte(`{"t":"lx","why":"gap"}`))
			l.broken = "gap"
			return
		}
		l.setOpen(now)
		l.send(l.ctl("lk"))
		l.resend(now)
	case "lk":
		if !l.open || !l.pending.IsZero() {
			if m.A < l.lostUpTo {
				l.broken = "gap"
				return
			}
			l.setOpen(now)
			l.putOn(l.ctl("ak"), now) // tells the peer we are here now
			l.lastAck, l.ackDue = now, false
			l.resend(now)
		}
	case "lx":
		l.logf("open refused: %s", m.Why)
		l.pending = time.Time{}
		switch m.Why {
		case "nosession", "token", "full", "closed", "banned", "password", "gap":
			l.broken = m.Why
		default:
			l.refused = now
		}
	}
}

// setOpen marks the handshake done (again, after a resume).
func (l *link) setOpen(now time.Time) {
	l.pending, l.relayTok = time.Time{}, ""
	if l.open {
		return
	}
	l.open, l.openSince, l.lastSend = true, now, now
	l.logf("open")
}

// --- opening --------------------------------------------------------------------------------

// tryOpen sends an open (again after linkOpenRetry while unanswered).
func (l *link) tryOpen(now time.Time) {
	retry := linkOpenRetry
	if !l.open {
		retry = linkFirstRetry // a new session: the host may need a moment to expect us
	}
	if !l.lastOpen.IsZero() && now.Sub(l.lastOpen) < retry {
		return
	}
	l.lastOpen = now
	if l.pending.IsZero() {
		l.pending = now
	}
	m := frame{T: "lo", A: l.recvSeq, ID: fmt.Sprint(l.key)}
	if l.relayTok != "" {
		m.Tok, m.Res = l.relayTok, true
	} else if !l.open && l.nextSeq == 1 && l.recvSeq == 0 {
		m.Tok = l.tok // the first open of a new session brings the token
	} else {
		m.Res = true // later opens continue the session
	}
	b, _ := json.Marshal(m)
	l.send(b)
}

// tick keeps the link going: acknowledgements, keep-alives, resends and opens.
func (l *link) tick(now time.Time) {
	if l.broken != "" {
		return
	}
	if l.open {
		if now.Sub(l.lastSend) >= linkKeepEvery || (l.ackDue && now.Sub(l.lastAck) >= linkAckEvery) {
			l.putOn(l.ctl("ak"), now)
			l.lastAck, l.ackDue = now, false
		}
		// Lines the peer has not acknowledged for a while were lost (the last lines before a quiet
		// spell, or a relay queue that overflowed): send the oldest again. Waiting twice as long
		// each time it brings nothing, so a slow relay is not kept full of copies of lines that
		// are still on their way.
		if len(l.unacked) > 0 && now.Sub(l.lastProgress) >= linkResendWait && now.Sub(l.lastResend) >= l.resendWait {
			if !l.lastResend.IsZero() && l.lastResend.After(l.lastProgress) {
				if l.resendWait *= 2; l.resendWait > linkResendCap {
					l.resendWait = linkResendCap
				}
			}
			l.resendUpTo(linkResendMax, now)
		}
	}
	if !l.initiator || !l.allowed(now) {
		return
	}
	if !l.open || l.relayTok != "" { // the first open, or the relay is back: take the new token to the host
		l.tryOpen(now)
	}
}

// opened reports whether the link carries traffic.
func (l *link) opened() bool { return l.open }

// lastAnyRx is when anything last arrived from the peer (the link's creation when nothing has).
func (l *link) lastAnyRx() time.Time {
	if l.lastRx.After(l.created) {
		return l.lastRx
	}
	return l.created
}

// health is the link's line in bridge.log's minute report: lines in and out per second, lines sent
// again, gap requests, what waits for an acknowledgement and how long lines take to be
// acknowledged (average and worst over the period), and when the peer was last heard. Counters
// start again after it.
func (l *link) health(now time.Time, secs float64) string {
	state := "not open"
	if l.open {
		state = "open"
	}
	heard := "never"
	if t := l.lastAnyRx(); !t.IsZero() {
		heard = fmt.Sprintf("%.1f s ago", now.Sub(t).Seconds())
	}
	if secs <= 0 {
		secs = 1
	}
	var avg time.Duration
	if l.stAckN > 0 {
		avg = l.ackSum / time.Duration(l.stAckN)
	}
	s := fmt.Sprintf("%s (%s): in %.1f/s, out %.1f/s, resent %d, gap requests %d, waiting for ack %d (%.1f KB), ack time %d ms (worst %d), held after a gap %d, heard %s",
		l.name, state, float64(l.stIn)/secs, float64(l.stOut)/secs, l.stResent, l.stRq, len(l.unacked),
		float64(l.unackedBytes)/1024, avg.Milliseconds(), l.ackMax.Milliseconds(), len(l.ooo), heard)
	l.stIn, l.stOut, l.stResent, l.stRq, l.stAckN, l.ackSum, l.ackMax = 0, 0, 0, 0, 0, 0, 0
	return s
}
