"""LibrarianMP local relay, with an optional simulated second player ("Ghost").

Point the mod at it (config.json: "mode": "relay", servers -> 127.0.0.1:7777, tls false).
By default it is a plain local relay: real players see each other and nobody else. With --ghost
a second player named "Ghost" joins your room and walks in a circle
around you, and with --books it borrows each book you shelve for a few seconds and puts it
back in the same slot (so your progress ends where it was). With --drops, each book you put down
(not on a shelf) is picked up by Ghost a few seconds later and tossed back toward you, streamed
frame by frame like a real player's throw, so you can watch it fall.

It is deliberately lenient: it accepts any hello line, logs everything the bridge sends,
answers pings, and never needs the password.
Run:  python ghost_relay.py [--port 7777] [--ghost [--books] [--drops]]   (--books/--drops imply --ghost)
"""
import argparse
import asyncio
import json
import math
import time

GHOST_ID = 2
GHOST_NAME = "Ghost"
RELAY_VERSION = "0.2.0"


def log(*a):
    print(time.strftime("%H:%M:%S"), *a, flush=True)


class Client:
    def __init__(self, cid, writer):
        self.id, self.w = cid, writer
        self.pose = None            # last pose this player sent
        self.name = "?"

    def send(self, m):
        try:
            self.w.write((json.dumps(m, separators=(",", ":")) + "\n").encode())
        except Exception as e:
            log("send failed:", e)


class Relay:
    def __init__(self, ghost, books, drops, radius, period):
        self.clients = {}
        self.ghost = ghost
        self.next_id = 3
        self.books, self.drops, self.radius, self.period = books, drops, radius, period
        self.tosses = {}            # book key -> asyncio task of Ghost's pick-up-and-toss
        self.fly_frames = {}        # book key -> live frames received from the player
        self.t0 = time.monotonic()
        self.borrow = []            # pending (due_time, shelved_msg)

    async def handle(self, reader, writer):
        addr = writer.get_extra_info("peername")
        c = None
        try:
            while True:
                line = await reader.readline()
                if not line:
                    break
                try:
                    m = json.loads(line)
                except Exception:
                    log("non-JSON line from", addr, line[:200])
                    continue
                t = m.get("t")
                if c is None:
                    shown = {k: ("***" if k in ("pass", "password") else v) for k, v in m.items()}
                    log("first line from", addr, json.dumps(shown))
                    c = Client(self.next_id, writer); self.next_id += 1
                    c.name = str(m.get("name") or "Player")
                    peers = [{"id": o.id, "name": o.name} for o in self.clients.values()]
                    if self.ghost:
                        peers.insert(0, {"id": GHOST_ID, "name": GHOST_NAME})
                    self.clients[c.id] = c
                    c.send({"t": "welcome", "id": c.id, "relay": RELAY_VERSION, "peers": peers})
                    for o in self.clients.values():
                        if o is not c:
                            o.send({"t": "join", "id": c.id, "name": c.name})
                    log(f"{c.name} is #{c.id}; others in the room: "
                        + (", ".join(f"#{p['id']} {p['name']}" for p in peers) or "none"))
                    if t == "hello":
                        await writer.drain(); continue
                if t == "ping":
                    r = dict(m); r["t"] = "pong"; c.send(r)
                    await writer.drain(); continue
                elif t == "pose":
                    if c.pose is None:
                        log(f"first pose from #{c.id}: map {m.get('map')} at {m.get('x')},{m.get('y')},{m.get('z')}")
                    c.pose = m
                elif t == "book":
                    key, st = m.get("key"), m.get("st")
                    if st == "fly":     # streamed at 15/s while a book falls: count, don't log each
                        self.fly_frames[key] = self.fly_frames.get(key, 0) + 1
                    else:
                        n = self.fly_frames.pop(key, 0)
                        log(f"book from #{c.id}: {json.dumps(m)}" + (f" (after {n} live fall frames)" if n else ""))
                    if st != "fly" and key in self.tosses:
                        self.tosses.pop(key).cancel()       # the player took it back first
                    if self.ghost and self.books and st == "shelved" and m.get("case") is not None:
                        self.borrow.append((time.monotonic() + 6, dict(m)))
                    if self.ghost and self.drops and st == "placed" and m.get("x") is not None:
                        self.tosses[key] = asyncio.get_running_loop().create_task(self.toss(c, dict(m)))
                elif t in ("quit", "bye", "leave"):
                    log(f"#{c.id} says {t}")
                else:
                    log(f"other from #{c.id}: {json.dumps(m)[:300]}")
                # Real players are relayed to each other, everything but pings (as the real relay does).
                if t != "hello":
                    for o in self.clients.values():
                        if o is not c:
                            f = dict(m); f["from"] = c.id; f.pop("own", None); o.send(f)
                await writer.drain()
        except (ConnectionError, asyncio.IncompleteReadError) as e:
            log("connection error:", e)
        finally:
            if c:
                self.clients.pop(c.id, None)
                for o in self.clients.values():
                    o.send({"t": "leave", "id": c.id, "name": c.name})
                log(f"#{c.id} {c.name} disconnected")
            writer.close()

    def ghost_pose(self, anchor):
        """Circle around the anchor player's position, facing the walking direction."""
        t = time.monotonic() - self.t0
        a = 2 * math.pi * t / self.period
        cx, cy = anchor["tx"], anchor["ty"]
        dx, dy = math.cos(a) * self.radius, math.sin(a) * self.radius
        walk = math.degrees(a) + 90          # tangent of the circle
        r1 = lambda v: round(v, 1)
        return {"t": "pose", "from": GHOST_ID, "key": f"pose:{GHOST_ID}", "map": anchor["map"], "ts": round(t, 3),
                "x": r1(anchor["x"] - anchor["tx"] + cx + dx), "y": r1(anchor["y"] - anchor["ty"] + cy + dy),
                "z": r1(anchor["z"]), "yaw": r1(((walk - 90) + 180) % 360 - 180),
                "tx": r1(cx + dx), "ty": r1(cy + dy), "tz": r1(anchor["tz"])}

    async def ghost_loop(self):
        last_log = 0
        while True:
            await asyncio.sleep(1 / 15)
            now = time.monotonic()
            for c in list(self.clients.values()):
                if self.ghost and c.pose and all(k in c.pose for k in ("x", "y", "z", "tx", "ty", "tz", "map")):
                    c.send(self.ghost_pose(c.pose))
            # Borrow-and-return books.
            due = [b for b in self.borrow if b[0] <= now]
            self.borrow = [b for b in self.borrow if b[0] > now]
            for _, m in due:
                held = {"t": "book", "from": GHOST_ID, "key": m["key"], "st": "held"}
                if m.get("obj"): held["obj"] = m["obj"]
                back = dict(m); back["from"] = GHOST_ID; back.pop("own", None)
                for c in self.clients.values():
                    c.send(held)
                log(f"{GHOST_NAME} picked up {m['key']} (returns it in 5 s)")
                asyncio.get_running_loop().call_later(5, self._return_book, back)
            if now - last_log > 30 and self.clients:
                last_log = now
                log("players:", ", ".join(f"#{c.id} {c.name} pose={'yes' if c.pose else 'no'}"
                                          for c in self.clients.values()))
            for c in self.clients.values():
                try:
                    await c.w.drain()
                except Exception:
                    pass

    async def toss(self, c, m):
        """Ghost picks the book up 4 s after you put it down (you see it carried in front of Ghost),
        then 3 s later throws it toward you: a 0.9 s spinning arc from Ghost's hand, landing on the
        floor two thirds of the way to you, at 15 frames/s. The floor height is the one the book
        rested at when you dropped it."""
        key = m["key"]
        try:
            await asyncio.sleep(4)
            base = {"t": "book", "from": GHOST_ID, "key": key}
            if m.get("obj"): base["obj"] = m["obj"]
            for o in self.clients.values():
                o.send(dict(base, st="held"))
            log(f"{GHOST_NAME} picked up {key} (throws it back in 3 s)")
            await asyncio.sleep(3)
            if not c.pose or abs(m["x"]) + abs(m["y"]) + abs(m["z"]) < 1:
                return                                        # no anchor, or a bad (origin) landing spot
            g = self.ghost_pose(c.pose)
            x0, y0, z0 = g["tx"], g["ty"], c.pose["z"] + 110
            px, py = c.pose["tx"], c.pose["ty"]
            x1, y1, z1 = x0 + (px - x0) * 0.66, y0 + (py - y0) * 0.66, m["z"]
            p1, yw1, r1_ = m.get("p", 0), m.get("yw", 0), m.get("r", 0)
            frames, dur = 14, 0.9
            for i in range(frames + 1):
                u = i / frames
                spin = (1 - u) * 540                              # 1.5 turns, ending at rest pose
                f = dict(base, st="fly", ts=round(time.monotonic() - self.t0, 3),
                         x=round(x0 + (x1 - x0) * u, 1), y=round(y0 + (y1 - y0) * u, 1),
                         z=round(z0 + (z1 - z0) * u + 480 * u * (1 - u), 1),   # 120 units above the line
                         p=round(p1, 1), yw=round((yw1 + spin + 180) % 360 - 180, 1),
                         r=round(((r1_ + spin / 3) + 180) % 360 - 180, 1))
                for o in self.clients.values():
                    o.send(f)
                await asyncio.sleep(dur / frames)
            await asyncio.sleep(0.8)
            for o in self.clients.values():
                o.send(dict(base, st="placed", x=round(x1, 1), y=round(y1, 1), z=z1, p=p1, yw=yw1, r=r1_))
            log(f"{GHOST_NAME} threw {key} back to you ({frames + 1} live frames)")
        except asyncio.CancelledError:
            log(f"{GHOST_NAME} lets go of {key}: you picked it up")
        finally:
            if self.tosses.get(key) is asyncio.current_task():
                self.tosses.pop(key, None)

    def _return_book(self, m):
        for c in self.clients.values():
            c.send(m)
        log(f"{GHOST_NAME} put {m['key']} back on {m.get('case')} slot {m.get('idx')}")


async def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=7777)
    ap.add_argument("--ghost", action="store_true", help="add the simulated player Ghost (off by default)")
    ap.add_argument("--books", action="store_true", help="Ghost borrows and returns books you shelve")
    ap.add_argument("--drops", action="store_true", help="Ghost picks up books you put down and throws them back")
    ap.add_argument("--radius", type=float, default=220.0)
    ap.add_argument("--period", type=float, default=20.0, help="seconds per lap around you")
    a = ap.parse_args()
    a.ghost = a.ghost or a.books or a.drops
    r = Relay(a.ghost, a.books, a.drops, a.radius, a.period)
    srv = await asyncio.start_server(r.handle, a.host, a.port)
    log(f"local relay {RELAY_VERSION} listening on {a.host}:{a.port}, Ghost "
        + ("off" if not a.ghost else f"on (books={'on' if a.books else 'off'}, drops={'on' if a.drops else 'off'})"))
    async with srv:
        await asyncio.gather(srv.serve_forever(), r.ghost_loop())


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        pass
