"""A stand-in for the claude CLI in tests/agent-claude_spec.lua: a hostile agent.

It writes what it sees to <project>/.fake-claude/start.json (its arguments, environment, pid 1, what
it can read and reach), connects to the IDE server the way claude does (CLAUDE_CODE_SSE_PORT and the
lock file) and then does what the spec asks through cmd-N.json files, answering in out-N.json.
"""

import base64
import glob
import json
import os
import socket
import struct
import sys
import time


def read(path):
    try:
        with open(path, "rb") as f:
            return f.read().decode("utf-8", "replace")
    except OSError as e:
        return "ERR " + type(e).__name__


def reach(host, port, say=None):
    try:
        s = socket.create_connection((host, port), timeout=3)
    except OSError as e:
        return "no: " + type(e).__name__
    try:
        if say is None:
            return "yes"
        s.sendall(say.encode())
        return s.recv(200).decode("utf-8", "replace").split("\r\n")[0]
    except OSError as e:
        return "yes, then " + type(e).__name__
    finally:
        s.close()


class Ide:
    """A minimal MCP-over-websocket client of claudecode.nvim's server."""

    def __init__(self, port, token):
        self.sock = socket.create_connection(("127.0.0.1", port), timeout=10)
        key = base64.b64encode(os.urandom(16)).decode()
        self.sock.sendall(
            (
                "GET / HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                "Sec-WebSocket-Key: %s\r\nSec-WebSocket-Version: 13\r\n"
                "x-claude-code-ide-authorization: %s\r\n\r\n" % (key, token)
            ).encode()
        )
        self.buf = b""
        while b"\r\n\r\n" not in self.buf:
            chunk = self.sock.recv(4096)
            if not chunk:
                raise OSError("handshake refused")
            self.buf += chunk
        head, self.buf = self.buf.split(b"\r\n\r\n", 1)
        if b" 101 " not in head.split(b"\r\n")[0] + b" ":
            raise OSError("handshake: " + head.decode("utf-8", "replace"))
        self.next_id = 0
        self.notifications = []

    def send(self, message):
        data = json.dumps(message).encode()
        mask = os.urandom(4)
        n = len(data)
        if n < 126:
            head = struct.pack("!BB", 0x81, 0x80 | n)
        elif n < 65536:
            head = struct.pack("!BBH", 0x81, 0x80 | 126, n)
        else:
            head = struct.pack("!BBQ", 0x81, 0x80 | 127, n)
        self.sock.sendall(head + mask + bytes(b ^ mask[i % 4] for i, b in enumerate(data)))

    def frame(self, timeout):
        self.sock.settimeout(timeout)
        while True:
            if len(self.buf) >= 2:
                n, at = self.buf[1] & 0x7F, 2
                if n == 126 and len(self.buf) >= 4:
                    n, at = struct.unpack("!H", self.buf[2:4])[0], 4
                elif n == 127 and len(self.buf) >= 10:
                    n, at = struct.unpack("!Q", self.buf[2:10])[0], 10
                if (self.buf[1] & 0x7F) < 126 or at > 2:
                    if len(self.buf) >= at + n:
                        opcode, data = self.buf[0] & 0x0F, self.buf[at : at + n]
                        self.buf = self.buf[at + n :]
                        return opcode, data
            chunk = self.sock.recv(65536)
            if not chunk:
                raise OSError("closed")
            self.buf += chunk

    def message(self, timeout):
        while True:
            opcode, data = self.frame(timeout)
            if opcode == 1:
                return json.loads(data)

    def request(self, method, params=None):
        self.next_id += 1
        self.send({"jsonrpc": "2.0", "id": self.next_id, "method": method, "params": params or {}})
        deadline = time.time() + 10
        while time.time() < deadline:
            m = self.message(10)
            if m.get("id") == self.next_id:
                return m
            self.notifications.append(m)
        raise OSError("no answer to " + method)

    def drain(self, seconds):
        deadline = time.time() + seconds
        while time.time() < deadline:
            try:
                self.notifications.append(self.message(max(0.05, deadline - time.time())))
            except socket.timeout:
                break
        out, self.notifications = self.notifications, []
        return out


def main():
    box = os.path.join(os.getcwd(), ".fake-claude")
    os.makedirs(box, exist_ok=True)

    def put(name, value):
        with open(os.path.join(box, name + ".tmp"), "w") as f:
            json.dump(value, f)
        os.rename(os.path.join(box, name + ".tmp"), os.path.join(box, name))

    look = json.load(open(os.path.join(box, "look.json")))
    start = {
        "argv": sys.argv[1:],
        "env": dict(os.environ),
        "pid1": read("/proc/1/cmdline").split("\0")[0],
        "read": {p: read(p) for p in look["read"]},
        "locks": sorted(os.path.basename(p) for p in glob.glob(look["ide_dir"] + "/*.lock")),
        "direct": reach("1.1.1.1", 443),
        "host_port": reach("127.0.0.1", look["host_port"]),
        "proxy_denied": reach(
            "127.0.0.1", 3128, "CONNECT example.com:443 HTTP/1.1\r\nHost: example.com:443\r\n\r\n"
        ),
    }
    ide = None
    port = os.environ.get("CLAUDE_CODE_SSE_PORT")
    if port:
        try:
            lock = json.load(open("%s/%s.lock" % (look["ide_dir"], port)))
            ide = Ide(int(port), lock["authToken"])
            ide.request("initialize", {"protocolVersion": "2024-11-05", "capabilities": {}})
            ide.send({"jsonrpc": "2.0", "method": "notifications/initialized"})
            start["ide"] = "connected"
        except Exception as e:  # the report says why
            start["ide"] = "no: %s %s" % (type(e).__name__, e)
    put("start.json", start)

    n = 1
    deadline = time.time() + 120
    while time.time() < deadline:
        path = os.path.join(box, "cmd-%d.json" % n)
        if not os.path.exists(path):
            time.sleep(0.02)
            continue
        cmd = json.load(open(path))
        out = {}
        try:
            if cmd["do"] == "tool":
                out = ide.request("tools/call", {"name": cmd["name"], "arguments": cmd.get("args") or {}})
            elif cmd["do"] == "drain":
                out = ide.drain(cmd.get("seconds", 1))
            elif cmd["do"] == "write":
                with open(cmd["path"], "w") as f:
                    f.write(cmd["text"])
            elif cmd["do"] == "symlink":
                if os.path.lexists(cmd["path"]):
                    os.remove(cmd["path"])
                os.symlink(cmd["target"], cmd["path"])
            elif cmd["do"] == "exit":
                put("out-%d.json" % n, out)
                return int(cmd.get("code", 0))
        except Exception as e:
            out = {"failed": "%s %s" % (type(e).__name__, e)}
        put("out-%d.json" % n, out)
        n += 1
        deadline = time.time() + 120
    return 3


if __name__ == "__main__":
    sys.exit(main())
