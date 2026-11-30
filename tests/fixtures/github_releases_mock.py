#!/usr/bin/env python3
"""A stand-in for the part of GitHub's REST API that packaging/publish-aarch64.sh,
packaging/publish-github.sh and packaging/release-iso.sh use: releases (list, get by tag, create,
update, delete) and their assets (list, upload, delete), with GitHub's own
rules that matter to them: a release created without "make_latest" is made
the latest (GitHub's default, "true"), names outside
[A-Za-z0-9._-] are renamed, a draft is only visible with a token, and every
asset carries a "sha256:" digest.

    github_releases_mock.py PORT STATE_DIR

STATE_DIR/state.json holds the releases; STATE_DIR/faults holds one fault per
line, consumed when used: "fail-upload NAME" (a 500 after a partial asset),
"rename-upload NAME" (stores the name with "_" in place of its first "."),
"corrupt-upload NAME" (stores other bytes).
"""
import hashlib
import json
import os
import re
import sys
import urllib.parse
from http.server import BaseHTTPRequestHandler, HTTPServer

PORT, STATE = int(sys.argv[1]), sys.argv[2]
STATE_FILE = os.path.join(STATE, "state.json")
FAULTS = os.path.join(STATE, "faults")


def load():
    if os.path.exists(STATE_FILE):
        with open(STATE_FILE) as f:
            return json.load(f)
    return {"next": 1, "releases": []}


def save(s):
    with open(STATE_FILE + ".new", "w") as f:
        json.dump(s, f)
    os.replace(STATE_FILE + ".new", STATE_FILE)


def fault(kind, name):
    if not os.path.exists(FAULTS):
        return False
    with open(FAULTS) as f:
        lines = f.read().splitlines()
    want = f"{kind} {name}"
    if want not in lines:
        return False
    lines.remove(want)
    with open(FAULTS, "w") as f:
        f.write("".join(l + "\n" for l in lines))
    return True


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def reply(self, code, body=None):
        data = b"" if body is None else json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def body(self):
        return self.rfile.read(int(self.headers.get("Content-Length", 0)))

    def route(self, method):
        if self.headers.get("Authorization") != "Bearer test-token":
            return self.reply(401, {"message": "Bad credentials"})
        u = urllib.parse.urlparse(self.path)
        q = urllib.parse.parse_qs(u.query)
        s = load()
        rels = s["releases"]
        m = re.fullmatch(r"/repos/[^/]+/[^/]+/releases", u.path)
        if m and method == "GET":
            page, per = int(q.get("page", ["1"])[0]), int(q.get("per_page", ["30"])[0])
            out = [{k: r[k] for k in ("id", "tag_name", "name", "draft")} for r in rels]
            return self.reply(200, out[(page - 1) * per: page * per])
        if m and method == "POST":
            d = json.loads(self.body())
            if any(r["tag_name"] == d["tag_name"] and not r["draft"] for r in rels):
                return self.reply(422, {"message": "tag exists"})
            r = {"id": s["next"], "tag_name": d["tag_name"], "name": d["name"],
                 "draft": d.get("draft", False), "make_latest": d.get("make_latest", "true"),
                 "prerelease": d.get("prerelease", False),
                 "assets": []}
            s["next"] += 1
            rels.append(r)
            save(s)
            return self.reply(201, r)
        m = re.fullmatch(r"/repos/[^/]+/[^/]+/releases/tags/([^/]+)", u.path)
        if m and method == "GET":
            r = next((r for r in rels if r["tag_name"] == m[1] and not r["draft"]), None)
            if r is None:
                return self.reply(404, {"message": "Not Found"})
            return self.reply(200, r)
        m = re.fullmatch(r"/repos/[^/]+/[^/]+/releases/(\d+)", u.path)
        if m:
            r = next((r for r in rels if r["id"] == int(m[1])), None)
            if r is None:
                return self.reply(404, {"message": "Not Found"})
            if method == "DELETE":
                rels.remove(r)
                save(s)
                return self.reply(204)
            if method == "PATCH":
                d = json.loads(self.body())
                r.update({k: d[k] for k in ("draft", "make_latest") if k in d})
                save(s)
                return self.reply(200, r)
        m = re.fullmatch(r"/repos/[^/]+/[^/]+/releases/(\d+)/assets", u.path)
        if m:
            r = next((r for r in rels if r["id"] == int(m[1])), None)
            if r is None:
                return self.reply(404, {"message": "Not Found"})
            if method == "GET":
                page, per = int(q.get("page", ["1"])[0]), int(q.get("per_page", ["30"])[0])
                out = [{k: a[k] for k in ("id", "name", "size", "state", "digest")} for a in r["assets"]]
                return self.reply(200, out[(page - 1) * per: page * per])
            if method == "POST":
                name = q["name"][0]
                data = self.body()
                if any(a["name"] == name for a in r["assets"]):
                    return self.reply(422, {"message": "already_exists"})
                stored = re.sub(r"[^A-Za-z0-9._-]", "_", name)
                if fault("rename-upload", name):
                    stored = name.replace(".", "_", 1)
                if fault("corrupt-upload", name):
                    data = data + b"x"
                a = {"id": s["next"], "name": stored, "size": len(data), "state": "uploaded",
                     "digest": "sha256:" + hashlib.sha256(data).hexdigest()}
                s["next"] += 1
                if fault("fail-upload", name):
                    a["state"] = "starter"
                    a["size"] = len(data) // 2
                    r["assets"].append(a)
                    save(s)
                    return self.reply(500, {"message": "upload failed"})
                r["assets"].append(a)
                save(s)
                return self.reply(201, a)
        m = re.fullmatch(r"/repos/[^/]+/[^/]+/releases/assets/(\d+)", u.path)
        if m and method == "DELETE":
            for r in rels:
                for a in r["assets"]:
                    if a["id"] == int(m[1]):
                        r["assets"].remove(a)
                        save(s)
                        return self.reply(204)
            return self.reply(404, {"message": "Not Found"})
        return self.reply(404, {"message": f"no route {method} {u.path}"})

    def do_GET(self):
        self.route("GET")

    def do_POST(self):
        self.route("POST")

    def do_PATCH(self):
        self.route("PATCH")

    def do_DELETE(self):
        self.route("DELETE")


HTTPServer(("127.0.0.1", PORT), H).serve_forever()
