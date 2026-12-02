r"""Stand-in for LibrarianMP-Bridge.exe (relay mode only), for when Windows Smart App Control
blocks the unsigned bridge exe. Attaches to the game session that is already running.

    python py_bridge.py "<...>\Win64\Mods\LibrarianMP"

Reads ipc/out.N.jsonl from the mod and sends each line to the first reachable relay in
config.json; writes everything the relay sends into ipc/in.N.jsonl. Exits when the game closes
or the mod starts a new session.
"""
import json
import os
import socket
import ssl
import subprocess
import sys
import threading
import time

VERSION = "py-0.3.3"


def log(msg):
    line = time.strftime("%Y/%m/%d %H:%M:%S ") + msg
    print(line, flush=True)
    with open(os.path.join(IPC, "bridge.log"), "a", encoding="utf-8") as f:
        f.write(line + "\n")


def game_running():
    out = subprocess.run(["tasklist", "/FI", "IMAGENAME eq Librarian-Win64-Shipping.exe", "/NH"],
                         capture_output=True, text=True).stdout
    return "Librarian-Win64-Shipping" in out


def real_bridge_running():
    """The mod's own LibrarianMP-Bridge-<ver>.exe (when Smart App Control lets it run)."""
    out = subprocess.run(["tasklist", "/FO", "CSV", "/NH"], capture_output=True, text=True).stdout
    return any(line.lstrip('"').lower().startswith("librarianmp-bridge") for line in out.splitlines())


def session():
    try:
        with open(os.path.join(IPC, "session.txt"), encoding="utf-8") as f:
            return f.read().strip()
    except OSError:
        return None


class Inbox:
    def __init__(self):
        self.path = os.path.join(IPC, "in.1.jsonl")
        self.f = open(self.path, "a", encoding="utf-8", newline="\n")
        self.lock = threading.Lock()

    def put(self, m):
        line = m if isinstance(m, str) else json.dumps(m, separators=(",", ":"))
        with self.lock:
            self.f.write(line.rstrip("\n") + "\n")
            self.f.flush()


def connect(servers):
    for s in servers:
        host, port = s["server"].rsplit(":", 1)
        INBOX.put({"t": "net", "state": "connecting", "msg": s["server"], "bridge": VERSION})
        try:
            sock = socket.create_connection((host, int(port)), timeout=5)
            if s.get("tls"):
                sock = ssl.create_default_context().wrap_socket(sock, server_hostname=host)
            sock.settimeout(None)
            log(f"connected to {s['server']} (tls={bool(s.get('tls'))})")
            return sock
        except OSError as e:
            log(f"{s['server']}: {e}")
    return None


def reader(sock, stop):
    buf = b""
    while not stop.is_set():
        try:
            data = sock.recv(65536)
        except OSError:
            break
        if not data:
            break
        buf += data
        while b"\n" in buf:
            line, buf = buf.split(b"\n", 1)
            if line.strip():
                txt = line.decode("utf-8", "replace")
                if '"t":"pong"' not in txt.replace(" ", ""):
                    INBOX.put(txt)
                if '"t":"welcome"' in txt.replace(" ", ""):
                    log("joined room")
    stop.set()


def main():
    cfg = json.load(open(os.path.join(MOD, "config.json"), encoding="utf-8-sig"))
    servers = cfg.get("servers") or [{"server": cfg.get("server"), "tls": cfg.get("tls", False)}]
    sess = session()
    if real_bridge_running():
        # Two bridges on one session put you in the room twice: you see a copy of yourself and
        # your own book messages come back to you.
        print("The mod's own bridge (LibrarianMP-Bridge exe) is already running and connected,")
        print("so this stand-in is not needed. Exiting without connecting.", flush=True)
        return
    log(f"LibrarianMP python bridge {VERSION} session {sess}")
    sock = connect(servers)
    if not sock:
        INBOX.put({"t": "net", "state": "disconnected", "msg": "no relay reachable"})
        return
    hello = {"t": "hello", "name": cfg.get("name", "Player"), "pass": cfg.get("password", ""),
             "room": cfg.get("room", "library"), "ver": VERSION}
    sock.sendall((json.dumps(hello) + "\n").encode())
    stop = threading.Event()
    threading.Thread(target=reader, args=(sock, stop), daemon=True).start()

    gen, off, partial, last_check = 1, 0, b"", 0
    while not stop.is_set():
        path = os.path.join(IPC, f"out.{gen}.jsonl")
        try:
            with open(path, "rb") as f:
                f.seek(off)
                data = f.read()
        except OSError:
            data = b""
        if data:
            off += len(data)
            buf = partial + data
            *lines, partial = buf.split(b"\n")
            for line in lines:
                if not line.strip():
                    continue
                try:
                    m = json.loads(line)
                except ValueError:
                    continue
                if m.get("t") == "rotate":
                    gen, off, partial = int(m["gen"]), 0, b""
                    break
                if m.get("t") == "quit":
                    log("mod asked bridge to quit"); stop.set(); break
                sock.sendall(line + b"\n")
        else:
            time.sleep(0.03)
        if time.time() - last_check > 2:
            last_check = time.time()
            if session() != sess:
                log("session changed, exiting"); break
            if not game_running():
                log("game is no longer running, exiting"); break
    INBOX.put({"t": "net", "state": "disconnected", "msg": "bridge stopped"})
    sock.close()


if __name__ == "__main__":
    MOD = sys.argv[1]
    IPC = os.path.join(MOD, "ipc")
    INBOX = Inbox()
    main()
