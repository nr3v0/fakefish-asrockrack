#!/usr/bin/env python3
"""Stand-in for the web interface of an AMI MegaRAC SP-X BMC (the calls vmedia.sh makes).

    fake-ami.py <port> <calls.log> <share-dir>

It lists the *.iso files in <share-dir> as the images on the "NFS share" (tests/run.sh puts a
fake nfs-cp on the PATH that copies into that folder). A file named "unmountable" in the
folder makes the image list fail the way the real BMC does when it cannot mount the share; a
file named "unopenable" makes a start end in status 12 ("unable to open"), which the slot keeps
until it is stopped; a file named "slowstart" makes a start show status 100 once before it reads
"started", as one firmware does. Like the real BMC, a PUT that switches Remote Media on ignores "mount_cd"
in the same request.
The password "wrong" is rejected. The port also serves /isos/<name> as a download source.
"""
import json
import os
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import parse_qs

port, log_path, share = int(sys.argv[1]), sys.argv[2], sys.argv[3]
TOKEN, COOKIE = "csrf-token-1", "QSESSIONID=session-1"
general = {"id": 1, "local_media_support": 0, "remote_media_support": 0, "same_settings": 0,
           "mount_cd": 0, "cd_remote_server_address": "", "cd_remote_source_path": "",
           "cd_remote_share_type": "", "cd_remote_domain_name": "", "cd_remote_user_name": "",
           "mount_fd": 0, "mount_hd": 0}
cd = {"image_name": "", "status": 0}
sessions = {"open": 0}


def log(line):
    with open(log_path, "a") as f:
        f.write(line + "\n")


def images():
    names = sorted(n for n in os.listdir(share) if n.endswith(".iso"))
    return [{"id": i + 1, "image_index": i, "image_name": n, "image_type": 1} for i, n in enumerate(names)]


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, code, obj, headers=()):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        for k, v in headers:
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def body(self):
        return self.rfile.read(int(self.headers.get("Content-Length") or 0)).decode()

    def authorized(self):
        return COOKIE in (self.headers.get("Cookie") or "") and self.headers.get("X-CSRFTOKEN") == TOKEN and sessions["open"] > 0

    def handle_api(self, method):
        path = self.path
        if path == "/api/session" and method == "POST":
            form = parse_qs(self.body())
            user, password = form.get("username", [""])[0], form.get("password", [""])[0]
            log(f"POST /api/session username={user} password=<hidden>")
            if password == "wrong":
                return self.reply(401, {"error": "Invalid Authentication", "code": 15000})
            sessions["open"] += 1
            return self.reply(200, {"ok": 0, "privilege": 4, "CSRFToken": TOKEN}, [("Set-Cookie", COOKIE + "; path=/")])
        data = self.body() if method in ("POST", "PUT") else ""
        log(f"{method} {path} {data}".rstrip())
        if not self.authorized():
            return self.reply(401, {"error": "Invalid Authentication", "code": 15000})
        if path == "/api/session" and method == "DELETE":
            sessions["open"] -= 1
            return self.reply(200, {"ok": 0})
        if path == "/api/settings/media/general":
            if method == "PUT":
                new = json.loads(data)
                if general["remote_media_support"] == 0 and new.get("remote_media_support") == 1:
                    new["mount_cd"] = 0
                general.update(new)
            return self.reply(200, {k: v for k, v in general.items() if "password" not in k})
        mounted = general["remote_media_support"] == 1 and general["mount_cd"] == 1 and not os.path.exists(os.path.join(share, "unmountable"))
        if path == "/api/settings/media/remote/images" and method == "GET":
            if not mounted:
                return self.reply(500, {"error": "Could not mount the remote path", "code": 1078})
            return self.reply(200, images())
        if path == "/api/settings/media/remote/configurations" and method == "GET":
            if not mounted:
                return self.reply(200, [])
            now = cd["status"]
            if now == 100:
                cd["status"] = 1
            return self.reply(200, [{"id": 1, "media_type": 1, "media_index": 0, "image_name": cd["image_name"],
                                     "redirection_status": now, "session_index": 0 if now == 1 else 255}])
        if path == "/api/settings/media/remote/start-media" and method == "POST":
            want = json.loads(data)
            if not mounted or cd["status"] != 0 or want.get("image_name") not in [i["image_name"] for i in images()]:
                return self.reply(500, {"error": "Error starting the remote media redirection", "code": 1090})
            cd.update(image_name=want["image_name"], status=12 if os.path.exists(os.path.join(share, "unopenable"))
                      else 100 if os.path.exists(os.path.join(share, "slowstart")) else 1)
            return self.reply(200, want)
        if path == "/api/settings/media/remote/stop-media" and method == "POST":
            cd.update(image_name="", status=0)
            return self.reply(200, json.loads(data))
        return self.reply(404, {"error": "Invalid API Call", "code": 1010})

    def do_GET(self):
        if self.path.startswith("/isos/"):
            body = b"ISO " + self.path.encode() + b"\n"
            self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        self.handle_api("GET")

    def do_POST(self):
        self.handle_api("POST")

    def do_PUT(self):
        self.handle_api("PUT")

    def do_DELETE(self):
        self.handle_api("DELETE")


HTTPServer(("127.0.0.1", port), Handler).serve_forever()
