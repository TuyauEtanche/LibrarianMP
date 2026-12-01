"""LibrarianMP ghost relay: a tiny local relay with a simulated second player built in.

Point the mod at it (config.json: "mode": "relay", servers -> 127.0.0.1:7777, tls false),
start the game, and a second player named "Ghost" joins your room. Ghost walks in a circle
around you, and with --books it borrows each book you shelve for a few seconds and puts it
back in the same slot (so your progress ends where it was).

It is deliberately lenient: it accepts any hello line, logs everything the bridge sends,
answers pings, and never needs the password. Run:  python ghost_relay.py [--port 7777] [--books]
"""
import argparse
import asyncio
import json
import math
import time

GHOST_ID = 2
GHOST_NAME = "Ghost"
RELAY_VERSION = "0.1.0"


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
    def __init__(self, books, radius, period):
        self.clients = {}
        self.next_id = 3
        self.books, self.radius, self.period = books, radius, period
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
                    shown = {k: ("***" if k == "password" else v) for k, v in m.items()}
                    log("first line from", addr, json.dumps(shown))
                    c = Client(self.next_id, writer); self.next_id += 1
                    c.name = str(m.get("name") or "Player")
                    self.clients[c.id] = c
                    c.send({"t": "welcome", "id": c.id, "relay": RELAY_VERSION,
                            "peers": [{"id": GHOST_ID, "name": GHOST_NAME}]})
                    log(f"{c.name} is #{c.id}; sent welcome with {GHOST_NAME} #{GHOST_ID}")
                    if t == "hello":
                        await writer.drain(); continue
                if t == "ping":
                    r = dict(m); r["t"] = "pong"; c.send(r)
                elif t == "pose":
                    if c.pose is None:
                        log(f"first pose from #{c.id}: map {m.get('map')} at {m.get('x')},{m.get('y')},{m.get('z')}")
                    c.pose = m
                elif t == "book":
                    log(f"book from #{c.id}: {json.dumps(m)}")
                    if self.books and m.get("st") == "shelved" and m.get("case") is not None:
                        self.borrow.append((time.monotonic() + 6, dict(m)))
                elif t in ("quit", "bye", "leave"):
                    log(f"#{c.id} says {t}")
                else:
                    log(f"other from #{c.id}: {json.dumps(m)[:300]}")
                # Real players are relayed to each other too.
                if t in ("pose", "book"):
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
        return {"t": "pose", "from": GHOST_ID, "key": f"pose:{GHOST_ID}", "map": anchor["map"],
                "x": r1(anchor["x"] - anchor["tx"] + cx + dx), "y": r1(anchor["y"] - anchor["ty"] + cy + dy),
                "z": r1(anchor["z"]), "yaw": r1(((walk - 90) + 180) % 360 - 180),
                "tx": r1(cx + dx), "ty": r1(cy + dy), "tz": r1(anchor["tz"])}

    async def ghost_loop(self):
        last_log = 0
        while True:
            await asyncio.sleep(1 / 15)
            now = time.monotonic()
            for c in list(self.clients.values()):
                if c.pose and all(k in c.pose for k in ("x", "y", "z", "tx", "ty", "tz", "map")):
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

    def _return_book(self, m):
        for c in self.clients.values():
            c.send(m)
        log(f"{GHOST_NAME} put {m['key']} back on {m.get('case')} slot {m.get('idx')}")


async def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=7777)
    ap.add_argument("--books", action="store_true", help="Ghost borrows and returns books you shelve")
    ap.add_argument("--radius", type=float, default=220.0)
    ap.add_argument("--period", type=float, default=20.0, help="seconds per lap around you")
    a = ap.parse_args()
    r = Relay(a.books, a.radius, a.period)
    srv = await asyncio.start_server(r.handle, a.host, a.port)
    log(f"ghost relay listening on {a.host}:{a.port} (books={'on' if a.books else 'off'})")
    async with srv:
        await asyncio.gather(srv.serve_forever(), r.ghost_loop())


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        pass
