"""Ghost: a simulated second player for solo testing of LibrarianMP.

Ghost is an ordinary player. It connects to a relay (the real relay server, also a local one: see
start-relay.bat), looks for an open game in the relay's lobby list, joins it the way a friend
would and walks in a circle around you. With --books it borrows each book you shelve for a few
seconds and puts it back in the same slot (so your progress ends where it was). With --drops,
each book you put down (not on a shelf) is picked up by Ghost a few seconds later and tossed
back toward you, streamed frame by frame like a real player's throw, so you can watch it fall.

Your game opens the game (it hosts) when it finds nobody to join, a few seconds after a level
loads; Ghost joins as soon as the lobby shows up in the relay's list. Point the mod at the same
relay in config.json ("servers" and "password"). Ghost reaches the host through the relay only.

Run:  python ghost.py [--server 127.0.0.1:7777] [--password ghost] [--books] [--drops]
"""
import argparse
import asyncio
import json
import math
import time

GHOST_NAME = "Ghost"
GHOST_KEY = str((1 << 63) | 0x6768)    # a Steam id above every real one: the host never opens Steam to it
HOST_HUB_ID = 1                          # the hosting player's id in the game


def log(*a):
    print(time.strftime("%H:%M:%S"), *a, flush=True)


class Ghost:
    def __init__(self, a):
        self.a = a
        self.t0 = time.monotonic()
        self.net = a.net
        self.my_id = None          # my player id in the game (the hub's welcome)
        self.anchor = None         # the host player's last pose
        self.tosses = {}           # book key -> task of Ghost's pick-up-and-toss
        self.fly_frames = {}
        self.borrow = []           # pending (due_time, shelved message)
        self.reset_link()

    def reset_link(self):
        self.send_seq = 0
        self.recv_seq = 0
        self.linked = False
        self.host_relay = None
        self.last_ack = 0.0
        self.last_sent = 0.0
        self.ack_due = False

    # --- the relay -------------------------------------------------------------------------------

    def send_relay(self, m):
        self.w.write((json.dumps(m, separators=(",", ":")) + "\n").encode())

    def tun(self, frame):
        self.send_relay({"t": "tun", "to": self.host_relay, "d": frame})
        self.last_sent = time.monotonic()

    # --- the link to the host (bridge/link.go) --------------------------------------------------

    def send_line(self, m):
        """Send one game message to the host."""
        if not self.linked:
            return
        self.send_seq += 1
        self.tun({"t": "f", "q": self.send_seq, "a": self.recv_seq, "d": m})
        self.ack_due = False

    def on_frame(self, f):
        t = f.get("t")
        if t == "lk":
            self.linked = True
            log("linked to the host through the relay")
            self.send_line({"t": "hello", "name": GHOST_NAME, "ver": self.net})
        elif t == "lo":                       # the host moves the link here: accept
            self.tun({"t": "lk", "a": self.recv_seq})
            self.linked = True
        elif t == "lx":
            log("the host refused the link:", f.get("why"))
            self.linked = False
        elif t == "f":
            q = f.get("q", 0)
            if q == self.recv_seq + 1:
                self.recv_seq = q
                self.ack_due = True
                self.on_game(f.get("d") or {})
            elif q <= self.recv_seq:
                self.ack_due = True
            else:                              # a gap: ask for it again
                self.tun({"t": "rq", "a": self.recv_seq})
        elif t == "rq":
            pass                               # the relay does not lose lines: nothing to resend

    # --- the game --------------------------------------------------------------------------------

    def on_game(self, m):
        t = m.get("t")
        if t == "welcome":
            self.my_id = m.get("id")
            others = ", ".join(f"#{p['id']} {p['name']}" for p in m.get("peers", []))
            log(f"in the game as #{self.my_id}; players: {others or 'none'}")
            # Ghost loads no save: it is ready at once. The host's hub then replays the library's
            # latest state and tells everyone that Ghost joined (bridge/hub.go).
            self.send_line({"t": "ready"})
        elif t == "pose" and m.get("from") == HOST_HUB_ID:
            if self.anchor is None:
                log(f"first pose from the host: map {m.get('map')} at {m.get('x')},{m.get('y')},{m.get('z')}")
            self.anchor = m
        elif t == "book" and m.get("from") == HOST_HUB_ID:
            key, st = m.get("key"), m.get("st")
            if st in ("fly", "carry"):         # streamed at 15/s while a book falls or is carried: count, don't log each
                self.fly_frames[key] = self.fly_frames.get(key, 0) + 1
            else:
                n = self.fly_frames.pop(key, 0)
                log(f"book from you: {json.dumps(m)}" + (f" (after {n} live fall frames)" if n else ""))
            if st not in ("fly", "carry") and key in self.tosses:
                self.tosses.pop(key).cancel()          # you took it back first
            if self.a.books and st == "shelved" and m.get("case") is not None:
                self.borrow.append((time.monotonic() + 6, dict(m)))
            if self.a.drops and st == "placed" and m.get("x") is not None:
                self.tosses[key] = asyncio.get_running_loop().create_task(self.toss(dict(m)))
        elif t in ("join", "leave"):
            log(f"{m.get('name')} {t}s")

    def pose(self):
        """Circle around the host player's position, facing the walking direction."""
        a = self.anchor
        t = time.monotonic() - self.t0
        ang = 2 * math.pi * t / self.a.period
        cx, cy = a["tx"], a["ty"]
        dx, dy = math.cos(ang) * self.a.radius, math.sin(ang) * self.a.radius
        walk = math.degrees(ang) + 90          # tangent of the circle
        r1 = lambda v: round(v, 1)
        return {"t": "pose", "key": f"pose:{self.my_id}", "own": True, "map": a["map"], "ts": round(t, 3),
                "x": r1(a["x"] - a["tx"] + cx + dx), "y": r1(a["y"] - a["ty"] + cy + dy),
                "z": r1(a["z"]), "yaw": r1(((walk - 90) + 180) % 360 - 180),
                "tx": r1(cx + dx), "ty": r1(cy + dy), "tz": r1(a["tz"])}

    def book(self, key, st, m=None, **extra):
        b = {"t": "book", "key": key, "st": st}
        if m and m.get("obj"):
            b["obj"] = m["obj"]
        b.update(extra)
        return b

    async def toss(self, m):
        """Ghost picks the book up 4 s after you put it down (you see it carried in front of Ghost),
        then 3 s later throws it toward you: a 0.9 s spinning arc from Ghost's hand, landing on the
        floor two thirds of the way to you, at 15 frames/s. The floor height is the one the book
        rested at when you dropped it."""
        key = m["key"]
        try:
            await asyncio.sleep(4)
            self.send_line(self.book(key, "held", m))
            log(f"{GHOST_NAME} picked up {key} (throws it back in 3 s)")
            await asyncio.sleep(3)
            a = self.anchor
            if not a or abs(m["x"]) + abs(m["y"]) + abs(m["z"]) < 1:
                return                                        # no anchor, or a bad (origin) landing spot
            g = self.pose()
            x0, y0, z0 = g["tx"], g["ty"], a["z"] + 110
            px, py = a["tx"], a["ty"]
            x1, y1, z1 = x0 + (px - x0) * 0.66, y0 + (py - y0) * 0.66, m["z"]
            p1, yw1, r1_ = m.get("p", 0), m.get("yw", 0), m.get("r", 0)
            frames, dur = 14, 0.9
            for i in range(frames + 1):
                u = i / frames
                spin = (1 - u) * 540                              # 1.5 turns, ending at rest pose
                self.send_line(self.book(key, "fly", m, ts=round(time.monotonic() - self.t0, 3),
                    x=round(x0 + (x1 - x0) * u, 1), y=round(y0 + (y1 - y0) * u, 1),
                    z=round(z0 + (z1 - z0) * u + 480 * u * (1 - u), 1),   # 120 units above the line
                    p=round(p1, 1), yw=round((yw1 + spin + 180) % 360 - 180, 1),
                    r=round(((r1_ + spin / 3) + 180) % 360 - 180, 1)))
                await asyncio.sleep(dur / frames)
            await asyncio.sleep(0.8)
            self.send_line(self.book(key, "placed", m, x=round(x1, 1), y=round(y1, 1), z=z1, p=p1, yw=yw1, r=r1_))
            log(f"{GHOST_NAME} threw {key} back to you ({frames + 1} live frames)")
        except asyncio.CancelledError:
            log(f"{GHOST_NAME} lets go of {key}: you picked it up")
        finally:
            if self.tosses.get(key) is asyncio.current_task():
                self.tosses.pop(key, None)

    def return_book(self, m):
        self.send_line(m)
        log(f"{GHOST_NAME} put {m['key']} back on {m.get('case')} slot {m.get('idx')}")

    async def act(self):
        """Ghost's own doings, 15 times a second: walk, borrow and return books, keep the link alive."""
        last_pose = 0.0
        while True:
            await asyncio.sleep(1 / 15)
            now = time.monotonic()
            if not self.linked:
                continue
            a = self.anchor
            if self.my_id is not None and a and all(k in a for k in ("x", "y", "z", "tx", "ty", "tz", "map")):
                self.send_line(self.pose())
            due = [b for b in self.borrow if b[0] <= now]
            self.borrow = [b for b in self.borrow if b[0] > now]
            for _, m in due:
                self.send_line(self.book(m["key"], "held", m))
                back = dict(m)
                back.pop("own", None)
                back.pop("from", None)
                log(f"{GHOST_NAME} picked up {m['key']} (returns it in 5 s)")
                asyncio.get_running_loop().call_later(5, self.return_book, back)
            if (self.ack_due and now - self.last_ack > 0.5) or now - self.last_sent > 5:
                self.last_ack = now
                self.ack_due = False
                self.tun({"t": "ak", "a": self.recv_seq})

    # --- finding and joining a game ----------------------------------------------------------------

    async def session(self):
        """One visit: connect, find a game, join it, play until something ends it."""
        host, _, port = self.a.server.rpartition(":")
        r, self.w = await asyncio.open_connection(host or "127.0.0.1", int(port))
        self.reset_link()
        self.send_relay({"t": "hello", "proto": 2, "pass": self.a.password, "name": GHOST_NAME, "ver": "ghost",
                         "net": self.net, "build": "", "steam": GHOST_KEY})
        self.send_relay({"t": "list", "sub": True})
        pinger = asyncio.get_running_loop().create_task(self.keepalive())
        joined = None
        try:
            while True:
                line = await asyncio.wait_for(r.readline(), 70)
                if not line:
                    log("the relay closed the connection")
                    return
                m = json.loads(line)
                t = m.get("t")
                if t == "error":
                    log(f"the relay says: {m.get('code')}: {m.get('msg')}")
                    return
                elif t == "lobbies" and joined is None:
                    for l in m.get("lobbies", []):
                        if l.get("host_steam") == GHOST_KEY or l.get("full") or l.get("locked"):
                            continue
                        if not l.get("compatible") and l.get("reason") == "net_version" and l.get("net"):
                            log(f"the game's bridge is {l['net']}: reconnecting as that")
                            self.net = l["net"]
                            return
                        if l.get("compatible"):
                            joined = l["id"]
                            log(f"joining {l.get('host')}'s game ({l.get('name')})")
                            self.send_relay({"t": "join_req", "lobby": joined, "steam": GHOST_KEY, "name": GHOST_NAME})
                            break
                elif t == "join_result":
                    if not m.get("ok"):
                        log("could not join:", m.get("reason"))
                        joined = None
                        await asyncio.sleep(3)
                        self.send_relay({"t": "list", "sub": True})
                    else:
                        self.host_relay = m["host_id"]
                        self.send_seq = 0
                        self.tun({"t": "lo", "a": 0, "id": GHOST_KEY, "tok": m["token"]})
                elif t == "tun" and m.get("from") == self.host_relay:
                    self.on_frame(m.get("d") or {})
                elif t == "lobby_closed":
                    log("the game ended:", m.get("reason"))
                    return
        finally:
            pinger.cancel()
            self.w.close()

    async def keepalive(self):
        while True:
            await asyncio.sleep(20)
            self.send_relay({"t": "ping"})

    async def run(self):
        acting = asyncio.get_running_loop().create_task(self.act())
        try:
            while True:
                try:
                    await self.session()
                except (ConnectionError, OSError, asyncio.TimeoutError, asyncio.IncompleteReadError) as e:
                    log("connection problem:", e or type(e).__name__)
                self.anchor, self.my_id = None, None
                log("looking again in 3 s")
                await asyncio.sleep(3)
        finally:
            acting.cancel()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--server", default="127.0.0.1:7777", help="the relay's host:port (no TLS)")
    ap.add_argument("--password", default="ghost", help="the relay's password")
    ap.add_argument("--net", default="0.9.0", help="bridge version to say hello with (learned from the game if different)")
    ap.add_argument("--books", action="store_true", help="Ghost borrows and returns books you shelve")
    ap.add_argument("--drops", action="store_true", help="Ghost picks up books you put down and throws them back")
    ap.add_argument("--radius", type=float, default=220.0)
    ap.add_argument("--period", type=float, default=20.0, help="seconds per lap around you")
    a = ap.parse_args()
    log(f"Ghost looking for a game on {a.server} (books={'on' if a.books else 'off'}, drops={'on' if a.drops else 'off'})")
    try:
        asyncio.run(Ghost(a).run())
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
