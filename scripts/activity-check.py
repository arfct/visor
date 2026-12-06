#!/usr/bin/env python3
"""Conformance check for the Activity Protocol v1 (docs/protocol.md).

Usage:
  activity-check.py <base-url> [--no-stream] [--token T] [--timeout S]
  activity-check.py --self-test
  activity-check.py --validate FILE...   (descriptor or snapshot .json, stream .txt)

Fetches the descriptor and snapshot, validates them against sections 2, 3
and 5 of the spec (the nine states, the reason vocabulary of 3.2, same_as, unread,
private, pinned, refs, resume_at, children),
checks that a request without `states` gets the base seven states only and
that a server advertising extended states accepts `states=` (3.4), checks
the browser-safety rules of 5.7 on loopback servers, then opens the event stream, waits for hello, snapshot and one ping,
reconnects with Last-Event-ID and checks for hello followed by resumed events
or a snapshot. Prints one line per check; exits 1 when any check fails.

Stdlib only, Python 3.9.
"""

import argparse
import datetime
import gzip
import http.client
import json
import re
import socket
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

BASE_STATES = ("needs_input", "blocked", "running", "waiting", "idle", "done", "failed")
# Extended states and the base state a server sends to a client that did not ask (3.4).
FALLBACK = {"queued": "running", "cancelled": "done"}
STATES = BASE_STATES + tuple(FALLBACK)
TERMINAL = ("done", "failed", "cancelled")
# Reason vocabulary (3.2): reason -> states it is valid with.
REASONS = {
    "permission": ("needs_input",),
    "question": ("needs_input",),
    "plan": ("needs_input",),
    "review": ("needs_input", "waiting"),
    "auth": ("needs_input", "blocked", "failed"),
    "rate_limit": ("blocked", "failed"),
    "quota": ("blocked", "failed"),
    "checks": ("blocked", "failed"),
    "conflict": ("blocked",),
    "stalled": ("blocked",),
    "offline": ("blocked",),
    "error": ("blocked", "waiting", "failed"),
    "budget": ("blocked", "failed"),
    "timeout": ("failed", "cancelled"),
    "refused": ("failed",),
    "starting": ("queued", "running"),
    "background": ("running",),
    "delegated": ("running",),
    "interrupted": ("waiting",),
    "scheduled": ("idle", "queued"),
    "paused": ("idle",),
    "snoozed": ("idle",),
    "external": ("idle",),
    "user": ("cancelled",),
    "superseded": ("cancelled",),
    "expired": ("cancelled",),
    "skipped": ("done",),
}
EXT_REASON_RE = re.compile(r"^x-[a-z0-9]+(-[a-z0-9_]+)+$")
SOURCE_RE = re.compile(r"^[a-z0-9][a-z0-9._-]{0,63}$")
ORIGIN_RE = re.compile(r"^[a-z0-9][a-z0-9._-]{0,62}$")
CURSOR_RE = re.compile(r"^[A-Za-z0-9._-]{1,64}$")
HEX_RE = re.compile(r"^#([0-9a-fA-F]{3}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$")
TIME_FIELDS = ("state_since", "started_at", "updated_at", "ended_at", "resume_at")
STRING_FIELDS = ("kind", "tool", "platform", "parent", "parent_source", "parent_origin",
                 "detail", "ask", "project", "url", "web_url", "model", "cwd", "branch")
LOOPBACK_HOSTS = ("127.0.0.1", "localhost", "::1", "[::1]")


_SECRET_QUERY = re.compile(r"((?:^|[?&;\s])(?:password|token)=)[^&#\s\"']*", re.I)
_USERINFO = re.compile(r"(\b[a-z][a-z0-9+.-]*://)[^/@\s\"']*@", re.I)


def redact(text):
    """Drops user info and password/token query values from anything printed (a Paseo URL can
    carry the daemon password; protocol 4.10)."""
    return _SECRET_QUERY.sub(r"\1redacted", _USERINFO.sub(r"\1", str(text)))


class Checker:
    def __init__(self, quiet=False):
        self.failures = 0
        self.passes = 0
        self.warnings = 0
        self.quiet = quiet
        self.lines = []

    def _emit(self, tag, name, msg):
        line = redact("%-4s %s%s" % (tag, name, (": " + msg) if msg else ""))
        self.lines.append(line)
        if not self.quiet:
            print(line, flush=True)

    def ok(self, name, msg=""):
        self.passes += 1
        self._emit("PASS", name, msg)

    def fail(self, name, msg=""):
        self.failures += 1
        self._emit("FAIL", name, msg)

    def warn(self, name, msg=""):
        self.warnings += 1
        self._emit("WARN", name, msg)

    def skip(self, name, msg=""):
        self._emit("SKIP", name, msg)

    def check(self, cond, name, msg_ok="", msg_fail=""):
        if cond:
            self.ok(name, msg_ok)
        else:
            self.fail(name, msg_fail)
        return cond


# ---------------------------------------------------------------- validation


def is_time(v):
    if isinstance(v, bool):
        return False
    if isinstance(v, (int, float)):
        return v >= 0
    if isinstance(v, str):
        s = v.strip()
        if s.endswith("Z") or s.endswith("z"):
            s = s[:-1] + "+00:00"
        # Python 3.9's fromisoformat wants exactly 0, 3 or 6 fraction digits.
        m = re.match(r"^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})(\.\d+)?([+-]\d{2}:\d{2})$", s)
        if not m:
            return False
        frac = (m.group(2) or "")[1:]
        frac = (frac + "000000")[:6] if frac else ""
        try:
            datetime.datetime.fromisoformat(m.group(1) + ("." + frac if frac else "") + m.group(3))
            return True
        except ValueError:
            return False
    return False


def icon_problems(v, where):
    """An icon is a string or {"url", "template"?, "color"?} (2.5)."""
    if v is None or isinstance(v, str):
        return []
    if not isinstance(v, dict) or not isinstance(v.get("url"), str):
        return ["%s: icon must be a string or an object with a string url" % where]
    p = []
    if v.get("template") is not None and not isinstance(v["template"], bool):
        p.append("%s: icon template must be a boolean" % where)
    col = v.get("color")
    if col is not None and (not isinstance(col, str) or not HEX_RE.match(col)):
        p.append("%s: icon color %r is not hex" % (where, col))
    return p


def validate_item(item, where, require_server_fields=True):
    """Return a list of problems with one item (empty when valid)."""
    p = []
    if not isinstance(item, dict):
        return ["%s: not an object" % where]
    try:
        size = len(json.dumps(item, separators=(",", ":")).encode("utf-8"))
    except (TypeError, ValueError):
        size = 0
    if size > 16 * 1024:
        p.append("%s: %d bytes serialized, over 16 KB" % (where, size))
    iid = item.get("id")
    if not isinstance(iid, str) or not (1 <= len(iid) <= 200):
        p.append("%s: id must be a string of 1 to 200 chars" % where)
    if not isinstance(item.get("title"), str):
        p.append("%s: title must be a string" % where)
    for f, rx in (("source", SOURCE_RE), ("origin", ORIGIN_RE)):
        v = item.get(f)
        if v is None:
            if require_server_fields:
                p.append("%s: %s is required from a server" % (where, f))
        elif not isinstance(v, str) or not rx.match(v):
            p.append("%s: %s %r does not match %s" % (where, f, v, rx.pattern))
    st = item.get("state")
    if st is not None and st not in STATES:
        p.append("%s: state %r is not one of the nine v1 states" % (where, st))
    p += reason_problems(st if st is not None else "running", item.get("reason"), where)
    same = item.get("same_as")
    if same is not None:
        if not (isinstance(same, dict) and isinstance(same.get("source"), str)
                and SOURCE_RE.match(same["source"]) and isinstance(same.get("id"), str) and same["id"]):
            p.append("%s: same_as needs a valid source and a string id" % where)
        elif same["source"] == item.get("source") and same["id"] == item.get("id"):
            p.append("%s: same_as names the item itself" % where)
    unread = item.get("unread")
    if unread is not None and not isinstance(unread, bool):
        p.append("%s: unread %r must be the boolean true, or absent (2.6)" % (where, unread))
    private = item.get("private")
    if private is not None and not isinstance(private, bool):
        p.append("%s: private %r must be the boolean true, or absent (2.7)" % (where, private))
    pinned = item.get("pinned")
    if pinned is not None and not isinstance(pinned, bool):
        p.append("%s: pinned %r must be the boolean true, or absent (2.8)" % (where, pinned))
    p += refs_problems(item.get("refs"), where)
    p += children_problems(item.get("children"), where)
    for f in STRING_FIELDS:
        v = item.get(f)
        if v is not None and not isinstance(v, str):
            p.append("%s: %s must be a string" % (where, f))
    for f in TIME_FIELDS:
        v = item.get(f)
        if v is not None and not is_time(v):
            p.append("%s: %s %r is not epoch seconds or ISO 8601 with a zone" % (where, f, v))
    via = item.get("via")
    if via is not None and (not isinstance(via, list) or not all(isinstance(x, str) for x in via)):
        p.append("%s: via must be an array of strings" % where)
    summ = item.get("summary")
    if summ is not None and (not isinstance(summ, list) or len(summ) > 2
                             or not all(isinstance(x, str) for x in summ)):
        p.append("%s: summary must be an array of up to 2 strings" % where)
    ppl = item.get("people")
    if ppl is not None and (not isinstance(ppl, list) or not all(isinstance(x, str) for x in ppl)):
        p.append("%s: people must be an array of strings" % where)
    prog = item.get("progress")
    if prog is not None and (isinstance(prog, bool) or not isinstance(prog, (int, float))
                             or not 0 <= prog <= 1):
        p.append("%s: progress must be a number from 0 to 1" % where)
    links = item.get("links")
    if links is not None:
        if not isinstance(links, list) or len(links) > 8:
            p.append("%s: links must be an array of up to 8" % where)
        else:
            for i, l in enumerate(links):
                if not (isinstance(l, dict) and isinstance(l.get("label"), str)
                        and isinstance(l.get("url"), str)):
                    p.append("%s: links[%d] needs string label and url" % (where, i))
    p += icon_problems(item.get("icon"), where + ".icon")
    color = item.get("color")
    if color is not None and (not isinstance(color, str) or not HEX_RE.match(color)):
        p.append("%s: color %r is not #RGB, #RRGGBB or #RRGGBBAA" % (where, color))
    ttl = item.get("ttl")
    if ttl is not None and (isinstance(ttl, bool) or not isinstance(ttl, (int, float)) or ttl < 0):
        p.append("%s: ttl must be a non-negative number" % where)
    meta = item.get("meta")
    if meta is not None:
        if not isinstance(meta, dict):
            p.append("%s: meta must be an object" % where)
        elif len(json.dumps(meta, separators=(",", ":")).encode("utf-8")) > 4096:
            p.append("%s: meta over 4 KB serialized" % where)
    if item.get("ended_at") is not None and st not in TERMINAL:
        p.append("%s: ended_at set in state %r (only done, failed and cancelled)" % (where, st))
    return p


def item_warnings(item, where):
    """Things a sender SHOULD NOT do that a receiver still accepts."""
    if not isinstance(item, dict):
        return []
    w = []
    if item.get("unread") is False:
        w.append("%s: unread is false; omit the field instead (2.6)" % where)
    if item.get("private") is False:
        w.append("%s: private is false; omit the field instead (2.7)" % where)
    if item.get("pinned") is False:
        w.append("%s: pinned is false; omit the field instead (2.8)" % where)
    refs = item.get("refs")
    if isinstance(refs, list) and len(refs) > MAX_REFS:
        w.append("%s: %d refs; send at most %d (2.9)" % (where, len(refs), MAX_REFS))
    return w


MAX_REFS = 100


def refs_problems(refs, where):
    """refs is an array of {origin?, source, id} objects with string values (2.9).

    Fields a ref object carries beyond those three are allowed: 2.9 reserves them.
    """
    if refs is None:
        return []
    if not isinstance(refs, list):
        return ["%s: refs must be an array of references (2.9)" % where]
    p = []
    for i, r in enumerate(refs):
        if not isinstance(r, dict):
            p.append("%s: refs[%d] must be an object (2.9)" % (where, i))
            continue
        for f in ("source", "id"):
            if not isinstance(r.get(f), str):
                p.append("%s: refs[%d] needs a string %s (2.9)" % (where, i, f))
        if r.get("origin") is not None and not isinstance(r["origin"], str):
            p.append("%s: refs[%d] origin must be a string, or absent (2.9)" % (where, i))
    return p


def children_problems(children, where):
    """children is an object of state name -> non-negative integer count (2.2)."""
    if children is None:
        return []
    if not isinstance(children, dict):
        return ["%s: children must be an object of counts by state (2.2)" % where]
    p = []
    for k, v in children.items():
        if k not in STATES:
            p.append("%s: children key %r is not one of the nine v1 states" % (where, k))
        elif isinstance(v, bool) or not isinstance(v, int) or v < 0:
            p.append("%s: children[%r] %r must be a non-negative integer" % (where, k, v))
    return p


def warn_items(c, name, items):
    w = [m for i, it in enumerate(items) for m in item_warnings(it, "items[%d]" % i)]
    if w:
        c.warn(name, "; ".join(w[:6]) + (" ..." if len(w) > 6 else ""))


def reason_problems(state, reason, where):
    """Problems with a reason as a producer sends it (3.2). A receiver is laxer: it drops what it does not know."""
    if reason is None:
        return []
    if not isinstance(reason, str) or not reason:
        return ["%s: reason must be a non-empty string" % where]
    if reason in REASONS:
        # A downgraded item keeps its reason (3.4), so a reason valid with an extended
        # state is also accepted with that state's fallback.
        ok_states = set(REASONS[reason]) | {FALLBACK[s] for s in REASONS[reason] if s in FALLBACK}
        if state in STATES and state not in ok_states:
            return ["%s: reason %r is not valid with state %r (valid with %s)"
                    % (where, reason, state, ", ".join(REASONS[reason]))]
        return []
    if EXT_REASON_RE.match(reason):
        return []
    return ["%s: reason %r is not in the vocabulary of 3.2 and is not an x-<tool>-<name> extension" % (where, reason)]


def downgrade(item, accepted=()):
    """The item as a server writes it for a client that accepts the given extended states (3.4)."""
    st = item.get("state")
    if st in FALLBACK and st not in accepted:
        item = dict(item, state=FALLBACK[st])
    return item


def extended_states(items):
    return sorted({i.get("state") for i in items if isinstance(i, dict) and i.get("state") in FALLBACK})


def validate_origin_obj(o, where):
    if not isinstance(o, dict):
        return ["%s: not an object" % where]
    oid = o.get("id")
    if not isinstance(oid, str) or not ORIGIN_RE.match(oid):
        return ["%s: id %r does not match %s" % (where, oid, ORIGIN_RE.pattern)]
    return []


def validate_directory(d, where):
    p = []
    if not isinstance(d, dict):
        return ["%s: not an object" % where]
    for m in ("projects", "people"):
        v = d.get(m)
        if v is None:
            continue
        if not isinstance(v, dict):
            p.append("%s.%s: not an object" % (where, m))
            continue
        for k, e in v.items():
            if e is not None and not isinstance(e, dict):
                p.append("%s.%s.%s: not an object" % (where, m, k))
            elif isinstance(e, dict):
                for f in ("icon", "symbol", "avatar"):
                    p += icon_problems(e.get(f), "%s.%s.%s.%s" % (where, m, k, f))
            if isinstance(e, dict) and m == "people" and "agent" in e \
                    and not isinstance(e["agent"], bool):
                p.append("%s.people.%s.agent: not a boolean" % (where, k))
    return p


def validate_snapshot(s, where, expect_origin=None):
    p = []
    if not isinstance(s, dict):
        return ["%s: not an object" % where], []
    if s.get("protocol") != "activity":
        p.append("%s: protocol is %r, want 'activity'" % (where, s.get("protocol")))
    if s.get("version") != 1:
        p.append("%s: version is %r, want 1" % (where, s.get("version")))
    p += validate_origin_obj(s.get("origin"), where + ".origin")
    if expect_origin and isinstance(s.get("origin"), dict) and s["origin"].get("id") != expect_origin:
        p.append("%s: origin.id %r differs from the descriptor's %r"
                 % (where, s["origin"].get("id"), expect_origin))
    if not is_time(s.get("taken_at")):
        p.append("%s: taken_at missing or not a time" % where)
    cur = s.get("cursor")
    if cur is not None and (not isinstance(cur, str) or not CURSOR_RE.match(cur)):
        p.append("%s: cursor %r not 1-64 chars of [A-Za-z0-9._-]" % (where, cur))
    origins = s.get("origins")
    if not isinstance(origins, list) or not origins:
        p.append("%s: origins must be a non-empty array" % where)
    else:
        for i, o in enumerate(origins):
            p += validate_origin_obj(o, "%s.origins[%d]" % (where, i))
            if isinstance(o, dict) and not isinstance(o.get("ok"), bool):
                p.append("%s.origins[%d]: ok must be a boolean" % (where, i))
        if isinstance(origins[0], dict) and isinstance(s.get("origin"), dict) \
                and origins[0].get("id") != s["origin"].get("id"):
            p.append("%s: origins[0] is %r, want this origin first" % (where, origins[0].get("id")))
    if s.get("directory") is not None:
        p += validate_directory(s["directory"], where + ".directory")
    items = s.get("items")
    if not isinstance(items, list):
        p.append("%s: items must be an array" % where)
        items = []
    seen = set()
    for i, it in enumerate(items):
        p += validate_item(it, "%s.items[%d]" % (where, i))
        if isinstance(it, dict):
            key = (it.get("origin"), it.get("source"), it.get("id"))
            if key in seen:
                p.append("%s.items[%d]: duplicate key %s" % (where, i, "/".join(map(str, key))))
            seen.add(key)
    return p, items


# ---------------------------------------------------------------- HTTP


class Client:
    def __init__(self, base, token=None, timeout=10.0):
        self.base = base.rstrip("/")
        self.token = token
        self.timeout = timeout

    def url(self, ref):
        return urllib.parse.urljoin(self.base + "/", ref)

    def headers(self, extra=None):
        h = {"User-Agent": "activity-check/1"}
        if self.token:
            h["Authorization"] = "Bearer " + self.token
        if extra:
            h.update(extra)
        return h

    def get(self, ref, extra=None):
        """Return (status, headers, body bytes). Never raises on HTTP errors."""
        req = urllib.request.Request(self.url(ref), headers=self.headers(extra))
        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as r:
                body = r.read()
                if r.headers.get("Content-Encoding") == "gzip":
                    body = gzip.decompress(body)
                return r.status, r.headers, body
        except urllib.error.HTTPError as e:
            return e.code, e.headers, e.read()

    def raw(self, ref, headers):
        """GET with full control over headers, including Host. Returns (status, headers)."""
        u = urllib.parse.urlsplit(self.url(ref))
        cls = http.client.HTTPSConnection if u.scheme == "https" else http.client.HTTPConnection
        conn = cls(u.hostname, u.port, timeout=self.timeout)
        try:
            path = u.path + ("?" + u.query if u.query else "")
            conn.putrequest("GET", path or "/", skip_host="Host" in headers,
                            skip_accept_encoding=True)
            for k, v in self.headers(headers).items():
                conn.putheader(k, v)
            conn.endheaders()
            r = conn.getresponse()
            r.read()
            return r.status, r.headers
        finally:
            conn.close()


class SSEStream:
    """Minimal SSE reader on http.client: yields (event, id, data, retry)."""

    def __init__(self, client, ref, last_event_id=None, idle_timeout=60.0):
        u = urllib.parse.urlsplit(client.url(ref))
        cls = http.client.HTTPSConnection if u.scheme == "https" else http.client.HTTPConnection
        self.conn = cls(u.hostname, u.port, timeout=idle_timeout)
        h = client.headers({"Accept": "text/event-stream", "Cache-Control": "no-store"})
        if last_event_id:
            h["Last-Event-ID"] = last_event_id
        path = u.path + ("?" + u.query if u.query else "")
        self.conn.request("GET", path, headers=h)
        self.resp = self.conn.getresponse()
        self.status = self.resp.status
        self.headers = self.resp.headers

    def events(self):
        ev, eid, data, retry = None, None, [], None
        while True:
            raw = self.resp.readline()
            if not raw:
                return
            line = raw.decode("utf-8", "replace").rstrip("\r\n")
            if line == "":
                if data or ev:
                    yield (ev or "message", eid, "\n".join(data), retry)
                ev, eid, data, retry = None, None, [], None
                continue
            if line.startswith(":"):
                continue
            field, _, value = line.partition(":")
            if value.startswith(" "):
                value = value[1:]
            if field == "event":
                ev = value
            elif field == "data":
                data.append(value)
            elif field == "id":
                eid = value
            elif field == "retry":
                retry = value

    def close(self):
        try:
            self.conn.close()
        except Exception:
            pass


# ---------------------------------------------------------------- checks


def run_checks(base, no_stream=False, token=None, timeout=10.0, ping_slack=10.0, quiet=False):
    c = Checker(quiet=quiet)
    c.base_only = True  # every request below omits states= unless it says otherwise
    cl = Client(base, token=token, timeout=timeout)
    host = urllib.parse.urlsplit(cl.base).hostname or ""
    loopback = host in LOOPBACK_HOSTS or host.startswith("127.")

    # Descriptor
    try:
        st, hd, body = cl.get(".well-known/activity")
    except (OSError, http.client.HTTPException) as e:
        c.fail("descriptor reachable", "%s: %s" % (cl.url(".well-known/activity"), e))
        return c
    if not c.check(st == 200, "descriptor status", "200", "got %d" % st):
        return c
    ctype = hd.get("Content-Type", "")
    c.check(ctype.startswith("application/json"), "descriptor content type", ctype,
            "got %r, want application/json" % ctype)
    try:
        desc = json.loads(body.decode("utf-8"))
    except (ValueError, UnicodeDecodeError) as e:
        c.fail("descriptor JSON", str(e))
        return c
    if not c.check(isinstance(desc, dict) and desc.get("protocol") == "activity",
                   "descriptor protocol", "activity",
                   "protocol is %r" % (desc.get("protocol") if isinstance(desc, dict) else desc)):
        return c
    vers = desc.get("versions")
    c.check(isinstance(vers, list) and 1 in vers, "descriptor versions", str(vers),
            "versions %r does not include 1" % (vers,))
    probs = validate_origin_obj(desc.get("origin"), "descriptor.origin")
    c.check(not probs, "descriptor origin", (desc.get("origin") or {}).get("id", "")
            if isinstance(desc.get("origin"), dict) else "", "; ".join(probs))
    origin_id = desc["origin"].get("id") if isinstance(desc.get("origin"), dict) else None
    caps = desc.get("capabilities")
    capsok = isinstance(caps, list) and all(isinstance(x, str) for x in caps)
    c.check(capsok and "snapshot" in caps, "descriptor capabilities", ", ".join(caps) if capsok else "",
            "capabilities %r must be an array including 'snapshot'" % (caps,))
    caps = caps if capsok else []
    eps = desc.get("endpoints") or {}
    if not isinstance(eps, dict):
        c.fail("descriptor endpoints", "not an object")
        eps = {}
    auth = desc.get("auth", "none")
    c.check(auth in ("none", "bearer"), "descriptor auth", auth, "auth %r" % auth)
    hb = desc.get("heartbeat", 15)
    if not c.check(isinstance(hb, (int, float)) and not isinstance(hb, bool) and hb > 0,
                   "descriptor heartbeat", "%ss" % hb, "heartbeat %r" % hb):
        hb = 15
    if "items" in desc:
        c.fail("descriptor has no items", "the descriptor must not contain items")
    adv = desc.get("states")
    if adv is None:
        adv = []
        c.ok("descriptor states", "absent: base seven only")
    elif isinstance(adv, list) and all(isinstance(x, str) for x in adv):
        unknown = [x for x in adv if x not in FALLBACK]
        c.check(not [x for x in adv if x in BASE_STATES], "descriptor states", ", ".join(adv),
                "states lists base states; it names extended states only")
        if unknown and not [x for x in adv if x in BASE_STATES]:
            c.warn("descriptor states", "unknown extended states %s" % ", ".join(unknown))
        adv = [x for x in adv if x in FALLBACK]
    else:
        c.fail("descriptor states", "states %r must be an array of strings" % (adv,))
        adv = []
    if auth == "bearer" and not token:
        c.skip("snapshot", "server requires a bearer token; pass --token")
        return c

    # Snapshot
    snap_ref = eps.get("snapshot", "activity/v1/snapshot")
    st, hd, body = cl.get(snap_ref, {"Accept-Encoding": "gzip"})
    if not c.check(st == 200, "snapshot status", "200", "got %d at %s" % (st, cl.url(snap_ref))):
        return c
    try:
        snap = json.loads(body.decode("utf-8"))
    except (ValueError, UnicodeDecodeError) as e:
        c.fail("snapshot JSON", str(e))
        return c
    probs, items = validate_snapshot(snap, "snapshot", origin_id)
    c.check(not probs, "snapshot valid", "%d items, %d origins" % (len(items), len(snap.get("origins") or [])),
            "%d problems: %s" % (len(probs), "; ".join(probs[:12]) + (" ..." if len(probs) > 12 else "")))
    warn_items(c, "snapshot true-only fields", items)
    ext = extended_states(items)
    c.check(not ext, "snapshot base states", "no extended state without states=",
            "%s sent to a client that did not ask; send the fallback (3.4)" % ", ".join(ext))
    sep = "&" if "?" in snap_ref else "?"
    if adv:
        stx, _, bodyx = cl.get(snap_ref + sep + "states=" + ",".join(adv))
        if c.check(stx == 200, "snapshot states= status", "200", "got %d" % stx):
            try:
                full = json.loads(bodyx.decode("utf-8"))
                probs, fitems = validate_snapshot(full, "snapshot states=", origin_id)
                c.check(not probs, "snapshot states= valid", "%d items, extended: %s"
                        % (len(fitems), ", ".join(extended_states(fitems)) or "none present"),
                        "; ".join(probs[:12]))
                want = {(i.get("source"), i.get("id")): downgrade(i).get("state") for i in fitems}
                got = {(i.get("source"), i.get("id")): i.get("state") for i in items}
                diff = [k for k in want if k in got and got[k] != want[k]
                        and got[k] in FALLBACK.values() and want[k] in FALLBACK.values()]
                c.check(not diff, "snapshot fallback", "queued as running, cancelled as done",
                        "%d items do not use the fallback table" % len(diff))
            except (ValueError, UnicodeDecodeError) as e:
                c.fail("snapshot states= JSON", str(e))
    else:
        stx, _, _ = cl.get(snap_ref + sep + "states=queued,cancelled")
        c.check(stx == 200, "snapshot ignores states=", "200", "status %d; unknown parameters must be ignored" % stx)
    if "events" in caps:
        c.check(isinstance(snap.get("cursor"), str), "snapshot cursor", snap.get("cursor", ""),
                "cursor is required with capability events")
    st2, _, body2 = cl.get(snap_ref + ("&" if "?" in snap_ref else "?") + "scope=local")
    if st2 == 200:
        try:
            local = json.loads(body2.decode("utf-8"))
            bad = [i for i in local.get("items", []) if isinstance(i, dict) and i.get("origin") != origin_id]
            c.check(not bad, "snapshot scope=local", "%d items" % len(local.get("items", [])),
                    "%d items from other origins" % len(bad))
        except (ValueError, AttributeError) as e:
            c.fail("snapshot scope=local", str(e))
    else:
        c.fail("snapshot scope=local", "status %d" % st2)
    etag = hd.get("ETag")
    if etag:
        st3, _, _ = cl.get(snap_ref, {"If-None-Match": etag})
        c.check(st3 in (200, 304), "snapshot If-None-Match", str(st3), "status %d" % st3)
        if st3 == 200:
            c.warn("snapshot If-None-Match", "ETag sent but 304 not returned (SHOULD; may have changed)")
    else:
        c.warn("snapshot ETag", "no ETag (SHOULD)")
    if hd.get("Access-Control-Allow-Origin"):
        c.fail("no CORS header", "Access-Control-Allow-Origin: %s" % hd.get("Access-Control-Allow-Origin"))
    else:
        c.ok("no CORS header")

    # Browser safety (5.7) on loopback servers
    if loopback:
        try:
            st, _ = cl.raw(snap_ref, {"Origin": "https://example.com"})
            c.check(st == 403, "foreign Origin rejected", "403", "got %d, want 403" % st)
            port = urllib.parse.urlsplit(cl.base).port
            st, _ = cl.raw(snap_ref, {"Origin": "http://127.0.0.1:%s" % port})
            c.check(st == 200, "own Origin accepted", "200", "got %d" % st)
            st, _ = cl.raw(snap_ref, {"Host": "rebind.example.com"})
            c.check(st == 403, "foreign Host rejected", "403", "got %d, want 403" % st)
        except (OSError, http.client.HTTPException) as e:
            c.fail("browser safety", str(e))
    else:
        c.skip("browser safety", "not a loopback server")

    # Stream
    if no_stream:
        c.skip("stream", "--no-stream")
        return c
    if "events" not in caps:
        c.skip("stream", "no 'events' capability; clients poll the snapshot")
        return c
    ev_ref = eps.get("events", "activity/v1/events")
    wait = hb + ping_slack
    last_id = check_stream_first(c, cl, ev_ref, origin_id, hb, wait)
    if last_id is None:
        return c
    check_stream_resume(c, cl, ev_ref, last_id, wait)
    return c


def parse_data(c, name, ev, data):
    try:
        d = json.loads(data)
    except ValueError as e:
        c.fail(name, "%s data is not JSON: %s" % (ev, e))
        return None
    if not isinstance(d, dict):
        c.fail(name, "%s data is not an object" % ev)
        return None
    return d


def check_event_body(c, ev, d, eid, origin_id, last):
    """Validate an event after hello. Returns problems list."""
    p = []
    if ev in ("snapshot", "upsert", "remove", "directory", "status"):
        if not eid:
            p.append("%s event has no id" % ev)
        elif not CURSOR_RE.match(eid):
            p.append("%s id %r is not a valid cursor" % (ev, eid))
    its_checked = []
    if ev == "snapshot":
        pr, its_checked = validate_snapshot(d, "snapshot event", origin_id)
        p += pr
    elif ev == "upsert":
        its = d.get("items")
        if not isinstance(its, list) or len(its) > 200:
            p.append("upsert items must be an array of at most 200")
        else:
            for i, it in enumerate(its):
                p += validate_item(it, "upsert.items[%d]" % i)
            its_checked = its
            warn_items(c, "upsert true-only fields", its)
    elif ev == "remove":
        its = d.get("items")
        if not isinstance(its, list):
            p.append("remove items must be an array")
        else:
            for i, k in enumerate(its):
                if not (isinstance(k, dict) and all(isinstance(k.get(f), str) for f in ("origin", "source", "id"))):
                    p.append("remove.items[%d] needs origin, source and id" % i)
    elif ev == "directory":
        p += validate_directory(d, "directory event")
    elif ev == "status":
        if not isinstance(d.get("origins"), list):
            p.append("status origins must be an array")
    elif ev == "ping":
        if not is_time(d.get("at")):
            p.append("ping at is not a time")
    if getattr(c, "base_only", False):
        ext = extended_states(its_checked)
        if ext:
            p.append("%s carries %s on a stream opened without states= (3.4)" % (ev, ", ".join(ext)))
    return p


def read_with_deadline(stream, deadline):
    """Yield events until the deadline passes (checked between events; the
    socket timeout bounds a single wait)."""
    it = stream.events()
    while time.time() < deadline:
        try:
            item = next(it)
        except StopIteration:
            return
        yield item


def check_stream_first(c, cl, ev_ref, origin_id, hb, wait):
    try:
        s = SSEStream(cl, ev_ref, idle_timeout=wait)
    except (OSError, http.client.HTTPException) as e:
        c.fail("stream connect", str(e))
        return None
    try:
        if not c.check(s.status == 200, "stream status", "200", "got %d" % s.status):
            return None
        ct = s.headers.get("Content-Type", "")
        c.check(ct.startswith("text/event-stream"), "stream content type", ct, "got %r" % ct)
        cc = s.headers.get("Cache-Control", "")
        if "no-store" not in cc:
            c.warn("stream Cache-Control", "got %r, want no-store" % cc)
        if s.headers.get("Content-Length"):
            c.fail("stream has no Content-Length", s.headers.get("Content-Length"))
        if s.headers.get("Content-Encoding"):
            c.fail("stream not compressed", s.headers.get("Content-Encoding"))
        seen_hello = seen_snap = seen_ping = False
        last_id = None
        prev_id = None
        problems = []
        t0 = time.time()
        try:
            for ev, eid, data, _retry in read_with_deadline(s, t0 + wait + 2):
                d = parse_data(c, "stream event", ev, data)
                if d is None:
                    return None
                if not seen_hello:
                    if not c.check(ev == "hello", "stream hello first", "", "first event is %r" % ev):
                        return None
                    seen_hello = True
                    c.check(d.get("version") == 1 and isinstance(d.get("origin"), dict)
                            and d.get("resumed") is False,
                            "stream hello body", "version 1, resumed false",
                            "got %s" % json.dumps(d)[:200])
                    continue
                if not seen_snap:
                    if not c.check(ev == "snapshot", "stream snapshot after hello", "",
                                   "second event is %r" % ev):
                        return None
                    seen_snap = True
                problems += check_event_body(c, ev, d, eid, origin_id, last_id)
                if eid:
                    last_id = eid
                    if prev_id is not None and prev_id == eid:
                        problems.append("event id %r repeated" % eid)
                    prev_id = eid
                if ev == "ping":
                    seen_ping = True
                    c.ok("stream ping", "after %.1fs (heartbeat %ss)" % (time.time() - t0, hb))
                    break
        except socket.timeout:
            pass
        if not seen_hello:
            c.fail("stream hello first", "no event within %.0fs" % wait)
            return None
        if not seen_ping:
            c.fail("stream ping", "no ping within %.0fs" % wait)
        c.check(not problems, "stream events valid", "", "; ".join(problems[:8]))
        return last_id if seen_snap and last_id else None
    finally:
        s.close()


def check_stream_resume(c, cl, ev_ref, last_id, wait):
    try:
        s = SSEStream(cl, ev_ref, last_event_id=last_id, idle_timeout=wait)
    except (OSError, http.client.HTTPException) as e:
        c.fail("resume connect", str(e))
        return
    try:
        if not c.check(s.status == 200, "resume status", "200", "got %d" % s.status):
            return
        it = s.events()
        try:
            ev, _eid, data, _ = next(it)
        except (StopIteration, socket.timeout):
            c.fail("resume hello", "no event")
            return
        d = parse_data(c, "resume hello", ev, data)
        if d is None:
            return
        if not c.check(ev == "hello" and isinstance(d.get("resumed"), bool), "resume hello",
                       "resumed %s" % d.get("resumed"), "first event %r %s" % (ev, data[:120])):
            return
        if d.get("resumed"):
            c.ok("resume", "server resumed from %s" % last_id)
            try:
                for ev2, eid2, _data2, _ in read_with_deadline(s, time.time() + 2):
                    if ev2 == "snapshot":
                        c.warn("resume", "snapshot after resumed:true (allowed as a resync)")
                    break
            except socket.timeout:
                pass
        else:
            try:
                ev2, _eid2, _data2, _ = next(it)
            except (StopIteration, socket.timeout):
                c.fail("resume snapshot", "resumed false but no snapshot followed")
                return
            c.check(ev2 == "snapshot", "resume snapshot", "resumed false, snapshot follows",
                    "resumed false, then %r" % ev2)
    finally:
        s.close()


# ---------------------------------------------------------------- files


def validate_descriptor(desc):
    p = []
    if not isinstance(desc, dict) or desc.get("protocol") != "activity":
        return ["descriptor: protocol must be 'activity'"]
    if not (isinstance(desc.get("versions"), list) and 1 in desc["versions"]):
        p.append("descriptor: versions must include 1")
    p += validate_origin_obj(desc.get("origin"), "descriptor.origin")
    caps = desc.get("capabilities")
    if not (isinstance(caps, list) and "snapshot" in caps):
        p.append("descriptor: capabilities must include 'snapshot'")
    if "items" in desc:
        p.append("descriptor: must not contain items")
    adv = desc.get("states")
    if adv is not None:
        if not (isinstance(adv, list) and all(isinstance(x, str) for x in adv)):
            p.append("descriptor: states must be an array of strings")
        elif [x for x in adv if x in BASE_STATES]:
            p.append("descriptor: states names extended states only, not the base seven")
    return p


def parse_sse_text(text):
    """Parse a recorded stream into (event, id, data) tuples."""
    out, ev, eid, data = [], None, None, []
    for line in text.splitlines() + [""]:
        if line == "":
            if data or ev:
                out.append((ev or "message", eid, "\n".join(data)))
            ev, eid, data = None, None, []
            continue
        if line.startswith(":"):
            continue
        f, _, v = line.partition(":")
        v = v[1:] if v.startswith(" ") else v
        if f == "event":
            ev = v
        elif f == "data":
            data.append(v)
        elif f == "id":
            eid = v
    return out


def validate_file(path):
    """Validate a descriptor, snapshot (.json) or recorded stream (.txt). Returns problems."""
    with open(path, encoding="utf-8") as f:
        text = f.read()
    if path.endswith(".json"):
        obj = json.loads(text)
        if isinstance(obj, dict) and "versions" in obj:
            return validate_descriptor(obj)
        return validate_snapshot(obj, "snapshot")[0]
    evs = parse_sse_text(text)
    p = []
    if not evs or evs[0][0] != "hello":
        p.append("stream: first event must be hello")
    c = Checker(quiet=True)
    for ev, eid, data in evs:
        try:
            d = json.loads(data)
        except ValueError:
            p.append("stream: %s data is not JSON" % ev)
            continue
        p += check_event_body(c, ev, d, eid, None, None)
    return p


def file_warnings(path):
    """Warnings for the items of a snapshot file. Empty for other files and for unreadable ones."""
    if not path.endswith(".json"):
        return []
    try:
        with open(path, encoding="utf-8") as f:
            obj = json.load(f)
    except (OSError, ValueError):
        return []
    items = obj.get("items") if isinstance(obj, dict) else None
    if not isinstance(items, list):
        return []
    return [m for i, it in enumerate(items) for m in item_warnings(it, "items[%d]" % i)]


# ---------------------------------------------------------------- self-test

FIXTURE_ORIGIN = {"id": "magritte", "name": "Magritte"}
FIXTURE_ITEMS = [
    {"origin": "magritte", "source": "hermes", "id": "20261204_052030_77d4fbe1",
     "kind": "conversation", "tool": "hermes", "platform": "discord",
     "title": "Notch LEDs", "state": "running", "state_since": 1796488421.99,
     "detail": "running tests", "summary": ["Flatten the notch LEDs", "Tests pass; writing the PR"],
     "project": "visor", "people": ["nicholas"],
     "url": "discord://-/channels/1/2", "web_url": "https://discord.com/channels/1/2",
     "started_at": 1796390430.61, "updated_at": 1796488413.28},
    {"origin": "magritte", "source": "hermes", "id": "20261205_083328_964af8",
     "kind": "subagent", "parent": "20261204_052030_77d4fbe1",
     "title": "Define the activity protocol", "state": "running", "project": "visor",
     "unread": True, "updated_at": 1796488408.99},
    {"origin": "magritte", "source": "ci", "id": "arfct/visor/run/1001",
     "kind": "run", "tool": "github", "platform": "github", "title": "CI on state-reasons",
     "state": "queued", "project": "visor", "branch": "state-reasons", "updated_at": 1796488400.0},
    {"origin": "magritte", "source": "ci", "id": "arfct/visor/run/1000",
     "kind": "run", "tool": "github", "platform": "github", "title": "CI on state-reasons",
     "state": "cancelled", "reason": "superseded", "project": "visor", "branch": "state-reasons",
     "updated_at": 1796488300.0, "ended_at": 1796488300.0},
    {"origin": "magritte", "source": "github", "id": "arfct/visor/pull/41",
     "kind": "pr", "tool": "github", "platform": "github", "title": "Flatten the notch LEDs",
     "state": "blocked", "reason": "checks", "project": "visor", "updated_at": 1796488200.0},
    {"origin": "magritte", "source": "acme", "id": "session-7",
     "kind": "session", "title": "Release notes", "state": "idle", "reason": "external",
     "resume_at": 1796492000.0, "private": True, "children": {"needs_input": 1, "running": 2},
     "detail": "waiting for the deploy", "updated_at": 1796488100.0},
    {"origin": "magritte", "source": "acme", "id": "coordinator",
     "kind": "session", "title": "Coordinator", "state": "needs_input", "ask": "3 decisions pending",
     "pinned": True,
     "refs": [{"source": "acme", "id": "session-7"},
              {"source": "hermes", "id": "20261204_052030_77d4fbe1"},
              {"origin": "delvaux", "source": "codex", "id": "not-held-here"}],
     "updated_at": 1796488050.0},
]


def make_fixture_server(broken=False, heartbeat=1):
    """A tiny v1 server on 127.0.0.1:<random>. broken=True serves bad data."""
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

    start = int(time.time())
    state = {"seq": 0, "lock": threading.Lock(), "events": []}

    def next_id():
        with state["lock"]:
            state["seq"] += 1
            return "%d-%d" % (start, state["seq"])

    def accepted_states(path):
        q = urllib.parse.parse_qs(urllib.parse.urlsplit(path).query)
        names = ",".join(q.get("states", [])).split(",")
        return tuple(n for n in names if n in FALLBACK)

    def snapshot(cursor, accepted=()):
        # broken=True ignores the fallback table and sends extended states to everyone.
        items = [dict(i) if broken else downgrade(dict(i), accepted) for i in FIXTURE_ITEMS]
        if broken:
            items[0]["state"] = "thinking"
            items[1].pop("origin")
            items[4]["reason"] = "permission"
            items[2]["unread"] = "yes"
            items[6]["pinned"] = "yes"
            items[6]["refs"] = [{"source": "acme"}]
        return {"protocol": "activity", "version": 1, "origin": FIXTURE_ORIGIN,
                "taken_at": time.time(), "cursor": cursor,
                "origins": [dict(FIXTURE_ORIGIN, ok=True, via=[], sources=[{"id": "hermes", "ok": True}])],
                "directory": {"projects": {"visor": {"title": "Visor", "icon": "icon/visor"}},
                              "people": {"nicholas": {"name": "Nicholas", "agent": False}}},
                "items": items}

    first_cursor = next_id()

    class H(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *a):
            pass

        def guard(self):
            host = (self.headers.get("Host") or "").rsplit(":", 1)[0].strip("[]")
            if host not in ("127.0.0.1", "localhost", "::1"):
                return False
            o = self.headers.get("Origin")
            if o:
                oh = urllib.parse.urlsplit(o).hostname or ""
                if oh not in ("127.0.0.1", "localhost", "::1"):
                    return False
            return True

        def send_json(self, code, obj, extra=None):
            b = json.dumps(obj).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(b)))
            for k, v in (extra or {}).items():
                self.send_header(k, v)
            self.end_headers()
            self.wfile.write(b)

        def do_GET(self):
            if not broken and not self.guard():
                return self.send_json(403, {"error": "Forbidden."})
            u = urllib.parse.urlsplit(self.path)
            if u.path == "/.well-known/activity":
                return self.send_json(200, {
                    "protocol": "activity", "versions": [1], "origin": FIXTURE_ORIGIN,
                    "software": "activity-check-fixture/1",
                    "capabilities": ["snapshot", "events", "directory"],
                    "states": list(FALLBACK),
                    "endpoints": {"snapshot": "activity/v1/snapshot", "events": "activity/v1/events"},
                    "auth": "none", "heartbeat": heartbeat})
            if u.path == "/activity/v1/snapshot":
                acc = accepted_states(self.path)
                body = snapshot(first_cursor, acc)
                etag = '"fixture-1-%s"' % "-".join(acc)
                if self.headers.get("If-None-Match") == etag and not broken:
                    self.send_response(304)
                    self.send_header("ETag", etag)
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                return self.send_json(200, body, {"ETag": etag})
            if u.path == "/activity/v1/events":
                return self.stream()
            return self.send_json(404, {"error": "Not found."})

        def write_event(self, ev, data, eid=None):
            out = ""
            if eid:
                out += "id: %s\n" % eid
            out += "event: %s\ndata: %s\n\n" % (ev, json.dumps(data, separators=(",", ":")))
            b = out.encode("utf-8")
            self.wfile.write(("%x\r\n" % len(b)).encode() + b + b"\r\n")
            self.wfile.flush()

        def stream(self):
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Accel-Buffering", "no")
            self.send_header("Transfer-Encoding", "chunked")
            self.end_headers()
            last = self.headers.get("Last-Event-ID")
            known = last is not None and last.startswith("%d-" % start)
            try:
                self.write_event("hello", {"version": 1, "origin": FIXTURE_ORIGIN,
                                           "heartbeat": heartbeat, "resumed": bool(known)})
                if known:
                    pass  # nothing changed since; resumed with no events
                else:
                    cur = next_id()
                    self.write_event("snapshot", snapshot(cur, accepted_states(self.path)), cur)
                    cur = next_id()
                    up = dict(FIXTURE_ITEMS[1], state="needs_input", ask="Allow Bash",
                              updated_at=time.time())
                    if broken:
                        up["progress"] = 3
                    self.write_event("upsert", {"items": [up]}, cur)
                for _ in range(30):
                    time.sleep(heartbeat)
                    self.write_event("ping", {"at": time.time()})
                self.write_event("bye", {"reason": "restarting", "retry": 1})
                self.wfile.write(b"0\r\n\r\n")
            except (BrokenPipeError, ConnectionResetError, OSError):
                pass
            self.close_connection = True

    srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
    srv.daemon_threads = True
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv


def self_test():
    ok = True
    B = {"id": "a", "title": "t", "source": "x", "origin": "y"}
    # Unit checks of the validators.
    unit = [
        (is_time(1796488425.09), "epoch time"),
        (is_time("2026-12-05T16:38:54Z"), "ISO time with Z"),
        (is_time("2026-12-05T16:38:54.1234+01:00"), "ISO time with offset and 4 fraction digits"),
        (not is_time("2026-12-05T16:38:54"), "ISO time without zone rejected"),
        (not validate_item({"id": "a", "title": "t", "source": "x", "origin": "y"}, "i"), "minimal item"),
        (validate_item({"id": "a", "title": "t", "source": "x", "origin": "y", "state": "needs-input"}, "i"),
         "alias state rejected from a server"),
        (not validate_item(dict(B, state="queued", reason="starting"), "i"), "queued with reason starting"),
        (not validate_item(dict(B, state="cancelled", reason="user", ended_at=1796488300), "i"),
         "cancelled with reason user and ended_at"),
        (validate_item(dict(B, state="running", ended_at=1796488300), "i"), "ended_at on a running item rejected"),
        (validate_item(dict(B, state="running", reason="permission"), "i"), "reason invalid with its state rejected"),
        (validate_item(dict(B, state="blocked", reason="thermal"), "i"), "reason outside the vocabulary rejected"),
        (not validate_item(dict(B, state="blocked", reason="x-devin-out_of_credits"), "i"),
         "extension reason accepted with any state"),
        (validate_item(dict(B, state="blocked", reason="x-Devin"), "i"), "malformed extension reason rejected"),
        (validate_item(dict(B, reason="permission"), "i"), "reason checked against the default state running"),
        (not validate_item(dict(B, state="done", reason="superseded"), "i")
         and not validate_item(dict(B, state="running", reason="starting"), "i")
         and validate_item(dict(B, state="done", reason="starting"), "i"),
         "a reason of an extended state is accepted with its fallback only"),
        (not validate_item(dict(B, unread=True), "i") and not item_warnings(dict(B, unread=True), "i"),
         "unread true accepted"),
        (not validate_item(dict(B, unread=False), "i") and item_warnings(dict(B, unread=False), "i"),
         "unread false accepted with a warning"),
        (validate_item(dict(B, unread="yes"), "i") and validate_item(dict(B, unread=1), "i"),
         "non-boolean unread rejected"),
        (not validate_item(dict(B, private=True), "i") and not item_warnings(dict(B, private=True), "i"),
         "private true accepted"),
        (not validate_item(dict(B, private=False), "i") and item_warnings(dict(B, private=False), "i"),
         "private false accepted with a warning"),
        (validate_item(dict(B, private="yes"), "i") and validate_item(dict(B, private=1), "i"),
         "non-boolean private rejected"),
        (not validate_item(dict(B, pinned=True), "i") and not item_warnings(dict(B, pinned=True), "i"),
         "pinned true accepted"),
        (not validate_item(dict(B, pinned=False), "i") and item_warnings(dict(B, pinned=False), "i"),
         "pinned false accepted with a warning"),
        (validate_item(dict(B, pinned="yes"), "i") and validate_item(dict(B, pinned=1), "i"),
         "non-boolean pinned rejected"),
        (not validate_item(dict(B, refs=[{"source": "claude-code", "id": "u"},
                                         {"origin": "delvaux", "source": "codex", "id": "v"}]), "i")
         and not validate_item(dict(B, refs=[]), "i"),
         "refs with and without origin accepted, and an empty array"),
        (not validate_item(dict(B, refs=[{"source": "x", "id": "u", "rel": "tracks"}]), "i"),
         "unknown ref field accepted"),
        (validate_item(dict(B, refs={"source": "x", "id": "u"}), "i") and validate_item(dict(B, refs="x/u"), "i")
         and validate_item(dict(B, refs=["x/u"]), "i"),
         "refs that is not an array of objects rejected"),
        (validate_item(dict(B, refs=[{"id": "u"}]), "i") and validate_item(dict(B, refs=[{"source": "x"}]), "i")
         and validate_item(dict(B, refs=[{"source": "x", "id": 7}]), "i")
         and validate_item(dict(B, refs=[{"source": None, "id": "u"}]), "i"),
         "ref without a string source and id rejected"),
        (validate_item(dict(B, refs=[{"origin": 1, "source": "x", "id": "u"}]), "i")
         and not validate_item(dict(B, refs=[{"origin": None, "source": "x", "id": "u"}]), "i"),
         "non-string ref origin rejected, null origin accepted as absent"),
        (not validate_item(dict(B, refs=[{"source": "x", "id": str(n)} for n in range(101)]), "i")
         and item_warnings(dict(B, refs=[{"source": "x", "id": str(n)} for n in range(101)]), "i")
         and not item_warnings(dict(B, refs=[{"source": "x", "id": str(n)} for n in range(100)]), "i"),
         "101 refs accepted with a warning, 100 without"),
        (not validate_item(dict(B, state="idle", reason="external", resume_at=1796492000), "i")
         and not validate_item(dict(B, state="idle", reason="snoozed", resume_at="2026-12-06T09:00:00Z"), "i"),
         "idle with reason external or snoozed and resume_at"),
        (validate_item(dict(B, resume_at="tomorrow"), "i") and validate_item(dict(B, resume_at=True), "i"),
         "resume_at that is not a time rejected"),
        (validate_item(dict(B, state="running", reason="external"), "i")
         and validate_item(dict(B, state="waiting", reason="snoozed"), "i"),
         "external and snoozed rejected outside idle"),
        (not validate_item(dict(B, state="waiting", reason="error"), "i")
         and validate_item(dict(B, state="idle", reason="error"), "i"),
         "error accepted with waiting, rejected with idle"),
        (not validate_item(dict(B, state="running", reason="delegated"), "i")
         and validate_item(dict(B, state="waiting", reason="delegated"), "i"),
         "delegated accepted with running only"),
        (not validate_item(dict(B, state="running", reason="starting"), "i")
         and not validate_item(dict(B, state="queued", reason="starting"), "i")
         and validate_item(dict(B, state="waiting", reason="starting"), "i"),
         "starting accepted with running and queued only"),
        (not validate_item(dict(B, children={"needs_input": 1, "running": 2, "queued": 0}), "i")
         and not validate_item(dict(B, children={}), "i"),
         "children counts by state accepted"),
        (validate_item(dict(B, children={"thinking": 1}), "i") and validate_item(dict(B, children={"running": -1}), "i")
         and validate_item(dict(B, children={"running": 1.5}), "i") and validate_item(dict(B, children={"running": True}), "i")
         and validate_item(dict(B, children=[1]), "i"),
         "children with an unknown state, a negative, fractional or boolean count, or a non-object rejected"),
        (not validate_item(dict(B, same_as={"source": "claude-code", "id": "u"}), "i"), "same_as accepted"),
        (validate_item(dict(B, same_as={"source": "x", "id": "a"}), "i"), "same_as naming itself rejected"),
        (downgrade({"state": "queued"})["state"] == "running" and downgrade({"state": "cancelled"})["state"] == "done",
         "fallback: queued is running, cancelled is done"),
        (downgrade({"state": "queued", "reason": "starting"}, ("queued",)) == {"state": "queued", "reason": "starting"}
         and downgrade({"state": "cancelled", "reason": "user"})["reason"] == "user",
         "fallback keeps the reason and leaves accepted states alone"),
        (all(s in STATES for v in REASONS.values() for s in v) and set(FALLBACK.values()) <= set(BASE_STATES),
         "reason table and fallback table name real states"),
        (validate_descriptor({"protocol": "activity", "versions": [1], "origin": FIXTURE_ORIGIN,
                              "capabilities": ["snapshot"], "states": ["running"]}),
         "descriptor states naming a base state rejected"),
        (validate_item({"id": "a", "title": "t", "source": "X", "origin": "y"}, "i"), "bad source rejected"),
        (validate_item({"id": "a", "title": "t", "source": "x", "origin": "y", "summary": ["1", "2", "3"]}, "i"),
         "3-line summary rejected"),
        (not validate_item({"id": "a", "title": "t", "source": "x", "origin": "y",
                            "icon": {"url": "symbol/visor", "template": True, "color": "#e8457a"}}, "i"),
         "object icon accepted"),
        (validate_item({"id": "a", "title": "t", "source": "x", "origin": "y", "icon": {"template": True}}, "i"),
         "icon without url rejected"),
        ("made-up-pw" not in redact("ws://:made-up-pw@h:6767/ws ws://h/ws?password=made-up-pw&x=1 token=made-up-pw"),
         "passwords and tokens redacted from output"),
        (redact("https://board.example/activity") == "https://board.example/activity", "plain URL unchanged"),
    ]
    for cond, name in unit:
        print("%-4s self-test unit: %s" % ("PASS" if cond else "FAIL", name))
        ok = ok and bool(cond)

    srv = make_fixture_server()
    base = "http://127.0.0.1:%d" % srv.server_address[1]
    print("---- good fixture at %s" % base)
    c = run_checks(base, ping_slack=3)
    srv.shutdown()
    good = c.failures == 0 and c.passes > 10
    print("%-4s self-test: good fixture passes (%d passed, %d failed)"
          % ("PASS" if good else "FAIL", c.passes, c.failures))
    ok = ok and good

    srv = make_fixture_server(broken=True)
    base = "http://127.0.0.1:%d" % srv.server_address[1]
    c = run_checks(base, ping_slack=3, quiet=True)
    srv.shutdown()
    want = ["snapshot valid", "snapshot base states", "foreign Origin rejected", "foreign Host rejected",
            "stream events valid"]
    failed = [l for l in c.lines if l.startswith("FAIL")]
    caught = all(any(w in l for l in failed) for w in want) \
        and any("snapshot valid" in l and "unread" in l for l in failed) \
        and any("snapshot valid" in l and "pinned" in l and "refs[0]" in l for l in failed)
    print("%-4s self-test: broken fixture is caught (%d failures: %s)"
          % ("PASS" if caught else "FAIL", len(failed), ", ".join(l.split(":")[0][5:] for l in failed)))
    ok = ok and caught

    srv = make_fixture_server()
    base = "http://127.0.0.1:%d" % srv.server_address[1]
    c = run_checks(base, no_stream=True, quiet=True)
    srv.shutdown()
    ns = c.failures == 0 and any("SKIP stream" in l for l in c.lines)
    print("%-4s self-test: --no-stream skips the stream" % ("PASS" if ns else "FAIL"))
    ok = ok and ns
    import os
    fx = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "Tests", "Fixtures", "activity")
    for name in ("descriptor.json", "snapshot.json", "events.txt", "snapshot-states.json", "snapshot-base.json"):
        path = os.path.join(fx, name)
        if not os.path.exists(path):
            print("SKIP self-test fixture %s: not found" % name)
            continue
        probs = validate_file(path)
        print("%-4s self-test fixture %s%s" % ("FAIL" if probs else "PASS", name,
                                              (": " + "; ".join(probs)) if probs else ""))
        ok = ok and not probs
    print("self-test %s" % ("passed" if ok else "FAILED"))
    return 0 if ok else 1


def main(argv=None):
    ap = argparse.ArgumentParser(description="Activity Protocol v1 conformance check")
    ap.add_argument("base", nargs="?", help="server base URL, e.g. http://127.0.0.1:8920")
    ap.add_argument("--self-test", action="store_true", help="run against the built-in fixture server")
    ap.add_argument("--no-stream", action="store_true", help="check descriptor and snapshot only")
    ap.add_argument("--validate", nargs="+", metavar="FILE",
                    help="validate descriptor/snapshot JSON or recorded stream files instead")
    ap.add_argument("--token", help="bearer token")
    ap.add_argument("--timeout", type=float, default=10.0, help="request timeout in seconds")
    ap.add_argument("--ping-slack", type=float, default=10.0,
                    help="seconds beyond the heartbeat to wait for a ping")
    a = ap.parse_args(argv)
    if a.self_test:
        return self_test()
    if a.validate:
        bad = 0
        for path in a.validate:
            probs = validate_file(path)
            for w in file_warnings(path):
                print(redact("WARN %s: %s" % (path, w)))
            bad += bool(probs)
            print(redact("%-4s %s%s" % ("FAIL" if probs else "PASS", path, (": " + "; ".join(probs)) if probs else "")))
        return 1 if bad else 0
    if not a.base:
        ap.error("base URL required (or --self-test)")
    c = run_checks(a.base, no_stream=a.no_stream, token=a.token, timeout=a.timeout,
                   ping_slack=a.ping_slack)
    print("%d passed, %d failed, %d warnings" % (c.passes, c.failures, c.warnings))
    return 1 if c.failures else 0


if __name__ == "__main__":
    sys.exit(main())
