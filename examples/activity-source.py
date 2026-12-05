#!/usr/bin/env python3
"""A minimal Activity Protocol v1 source (docs/protocol.md section 5): descriptor,
snapshot and event stream. Stdlib only, Python 3.9. docs/integrating.md explains it.

    python3 examples/activity-source.py [port] [items.json]

Items come from items.json (a JSON array, read again every second) or from SAMPLE.
Replace items() with a read of your own service's state.
"""
import itertools, json, re, socket, sys, time, urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8930
PATH = sys.argv[2] if len(sys.argv) > 2 else None
NAME = socket.gethostname().split(".")[0]
ORIGIN = {"id": re.sub(r"[^a-z0-9._-]", "-", NAME.lower()), "name": NAME}  # 5.2: the origin id rule
HEARTBEAT = 15
FALLBACK = {"queued": "running", "cancelled": "done"}  # 3.4: sent to clients that did not ask
SAMPLE = [{"id": "build-42", "title": "Build visor", "kind": "run", "state": "queued"},
          {"id": "deploy-7", "title": "Deploy site", "kind": "run", "state": "needs_input",
           "reason": "permission", "ask": "Approve the production deploy"}]
START, SEQ, SEEN = int(time.time()), itertools.count(1), {}


def items(accepted):
    """Every current item, whole. updated_at moves only when the item changes (5.4)."""
    out = []
    for raw in (json.load(open(PATH)) if PATH else SAMPLE):
        key = (raw.get("source", "example"), raw["id"])
        if SEEN.get(key, (None, 0))[0] != raw:
            SEEN[key] = (dict(raw), time.time())
        it = dict({"updated_at": SEEN[key][1]}, **raw, origin=ORIGIN["id"], source=key[0])
        if it.get("state") in FALLBACK and it["state"] not in accepted:
            it["state"] = FALLBACK[it["state"]]
        out.append(it)
    return out


def snapshot(accepted, cursor):
    return {"protocol": "activity", "version": 1, "origin": ORIGIN, "taken_at": time.time(),
            "cursor": cursor, "origins": [dict(ORIGIN, ok=True, via=[])], "items": items(accepted)}


class Handler(BaseHTTPRequestHandler):
    def reply(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def event(self, name, data, with_id=True):
        cursor = "%d-%d" % (START, next(SEQ))
        data = data(cursor) if callable(data) else data
        head = "id: %s\n" % cursor if with_id else ""
        self.wfile.write(("%sevent: %s\ndata: %s\n\n" % (head, name, json.dumps(data))).encode())
        self.wfile.flush()

    def do_GET(self):
        url = urllib.parse.urlsplit(self.path)
        accepted = urllib.parse.parse_qs(url.query).get("states", [""])[0].split(",")
        own = ("127.0.0.1", "localhost")  # 5.7: refuse other Host names and cross-site Origins
        host = self.headers.get("Host", "127.0.0.1").rsplit(":", 1)[0]
        origin = urllib.parse.urlsplit(self.headers.get("Origin") or "http://127.0.0.1").hostname
        if host not in own or origin not in own:
            return self.reply(403, {"error": "This request is not for this server."})
        if url.path == "/.well-known/activity":
            return self.reply(200, {"protocol": "activity", "versions": [1], "origin": ORIGIN,
                                    "software": "activity-source-example/1", "auth": "none",
                                    "capabilities": ["snapshot", "events"],
                                    "states": list(FALLBACK), "heartbeat": HEARTBEAT})
        if url.path == "/activity/v1/snapshot":
            return self.reply(200, snapshot(accepted, "%d-%d" % (START, next(SEQ))))
        if url.path != "/activity/v1/events":
            return self.reply(404, {"error": "No such path."})
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Accel-Buffering", "no")
        self.end_headers()
        try:  # No resume (5.5): every connection gets hello with resumed false, then a snapshot.
            self.event("hello", {"version": 1, "origin": ORIGIN, "heartbeat": HEARTBEAT, "resumed": False}, False)
            self.event("snapshot", lambda cursor: snapshot(accepted, cursor))
            held, pinged = {(i["source"], i["id"]): i for i in items(accepted)}, time.time()
            while True:
                time.sleep(1)
                now = {(i["source"], i["id"]): i for i in items(accepted)}
                changed = [i for k, i in now.items() if held.get(k) != i]
                gone = [{"origin": ORIGIN["id"], "source": s, "id": i} for s, i in held if (s, i) not in now]
                if changed:
                    self.event("upsert", {"items": changed})
                if gone:
                    self.event("remove", {"items": gone})
                held = now
                if time.time() - pinged >= HEARTBEAT:
                    pinged = time.time()
                    self.event("ping", {"at": pinged}, False)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def log_message(self, format, *args):
        pass


if __name__ == "__main__":
    ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
