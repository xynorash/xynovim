"""A stand-in for the claude CLI in tests/agent-sessions-run_spec.lua: a deterministic agent.

Like claude it takes --session-id / --resume <uuid>, --settings <json> (whose hooks it runs, at the
moments claude runs them) and a prompt, keeps a transcript in ~/.claude/projects, reads its terminal
in raw mode and takes a bracketed paste followed by Enter as one message. It writes what it was given
to <cwd>/.fake-agent/run-<n>.json, every message to inbox-<n>.json, and does what the spec asks
through cmd-<n>.json files, answering in out-<n>.json.
"""

import json
import os
import re
import select
import subprocess
import sys
import time
import tty

BOX = os.path.join(os.getcwd(), ".fake-agent")


def read(path):
    try:
        with open(path, "rb") as f:
            return f.read().decode("utf-8", "replace")
    except OSError as e:
        return "ERR " + type(e).__name__


def write_json(path, value):
    with open(path + ".tmp", "w") as f:
        json.dump(value, f)
    os.replace(path + ".tmp", path)


def numbered(prefix):
    n = 1
    while os.path.exists(os.path.join(BOX, "%s-%d.json" % (prefix, n))):
        n += 1
    return os.path.join(BOX, "%s-%d.json" % (prefix, n))


def parse(argv):
    out = {"session": None, "resume": False, "settings": {}, "prompt": None}
    i = 0
    while i < len(argv):
        a = argv[i]
        if a in ("--session-id", "--resume") and i + 1 < len(argv):
            out["session"], out["resume"] = argv[i + 1], a == "--resume"
            i += 2
        elif a == "--settings" and i + 1 < len(argv):
            out["settings"] = json.loads(argv[i + 1])
            i += 2
        else:
            out["prompt"] = argv[-1] if a == "--" else a
            i = len(argv) if a == "--" else i + 1
    return out


ARGS = parse(sys.argv[1:])


def hook(event, subject=None):
    """Run the hooks of `event` whose matcher fits `subject`, like claude: sh -c, JSON on stdin."""
    for group in ARGS["settings"].get("hooks", {}).get(event, []):
        matcher = group.get("matcher")
        if matcher and matcher != "*" and not (subject and re.fullmatch(matcher, subject)):
            continue
        for h in group.get("hooks", []):
            subprocess.run(
                ["sh", "-c", h["command"]],
                input=json.dumps({"hook_event_name": event}).encode(),
                check=False,
                capture_output=True,
            )


def transcript():
    slug = re.sub(r"[^A-Za-z0-9]", "-", os.getcwd())
    return os.path.join(os.path.expanduser("~/.claude/projects"), slug, "%s.jsonl" % ARGS["session"])


def remember(text):
    try:
        os.makedirs(os.path.dirname(transcript()), exist_ok=True)
        with open(transcript(), "a") as f:
            f.write(json.dumps({"text": text}) + "\n")
        return True
    except OSError:
        return False


def history():
    try:
        with open(transcript()) as f:
            return [json.loads(line)["text"] for line in f]
    except OSError:
        return []


def git(*args):
    r = subprocess.run(["git"] + list(args), capture_output=True, text=True, check=False)
    return {"code": r.returncode, "out": r.stdout, "err": r.stderr}


def command(cmd):
    what = cmd["do"]
    if what == "write":
        for path, text in cmd["files"].items():
            os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
            with open(path, "w") as f:
                f.write(text)
        hook("PostToolUse", "Write")
        return {"ok": True}
    if what == "hook":
        hook(cmd["event"], cmd.get("subject"))
        return {"ok": True}
    if what == "git":
        return git(*cmd["args"])
    if what == "read":
        return {"text": read(cmd["path"])}
    if what == "say":
        sys.stdout.write(cmd["text"] + "\r\n")
        sys.stdout.flush()
        return {"ok": True}
    if what == "exit":
        sys.exit(cmd.get("code", 0))
    return {"error": "unknown " + what}


def message(text):
    write_json(numbered("inbox"), {"text": text})
    remember(text)
    hook("UserPromptSubmit")
    sys.stdout.write("got a message\r\n")
    sys.stdout.flush()


def gate():
    """claude's folder-trust question, asked before any hook runs: "y" goes on, a bare Enter is
    "No, exit". The spec arms it with .fake-agent/trust-gate."""
    if not os.path.exists(os.path.join(BOX, "trust-gate")):
        return
    sys.stdout.write("Do you trust this folder? (Enter: No, exit)\r\n")
    sys.stdout.flush()
    got = b""
    while True:
        chunk = os.read(sys.stdin.fileno(), 4096)
        got += chunk
        if not chunk or b"\r" in got:
            break
    if not got.startswith(b"y"):
        write_json(numbered("refused"), {"typed": got.decode("utf-8", "replace")})
        sys.exit(1)


def main():
    os.makedirs(BOX, exist_ok=True)
    pid1 = read("/proc/1/comm").strip()
    before = history()
    tty.setraw(sys.stdin.fileno())
    gate()
    run = {
        "argv": sys.argv[1:],
        "cwd": os.getcwd(),
        "session": ARGS["session"],
        "resume": ARGS["resume"],
        "history": before,
        "prompt": ARGS["prompt"],
        "pid1": pid1,
        "secret": read(os.path.expanduser("~/.ssh/id_rsa")),
        "git_status": git("status", "--porcelain"),
        "git_log": git("log", "--format=%s", "-1"),
        "env": {k: os.environ.get(k) for k in ("CLAUDE_CODE_SSE_PORT", "GITHUB_TOKEN")},
    }
    hook("SessionStart", "resume" if ARGS["resume"] else "startup")
    if ARGS["prompt"]:
        remember(ARGS["prompt"])
        hook("UserPromptSubmit")
    sys.stdout.write("fake agent ready\r\n")
    sys.stdout.flush()
    write_json(numbered("run"), run)
    buf, done = b"", set()
    while True:
        r, _, _ = select.select([sys.stdin], [], [], 0.05)
        if r:
            chunk = os.read(sys.stdin.fileno(), 65536)
            if not chunk:
                return
            buf += chunk
            # a message: a bracketed paste, then Enter
            while True:
                m = re.search(rb"\x1b\[200~(.*?)\x1b\[201~\r", buf, re.S)
                if not m:
                    break
                buf = buf[m.end() :]
                message(m.group(1).decode("utf-8", "replace").replace("\r", "\n"))
        for name in sorted(os.listdir(BOX)):
            if name.startswith("cmd-") and name.endswith(".json") and name not in done:
                done.add(name)
                with open(os.path.join(BOX, name)) as f:
                    cmd = json.load(f)
                out = os.path.join(BOX, "out-" + name[4:])
                if os.path.exists(out):
                    continue
                if cmd["do"] == "exit":
                    write_json(out, {"ok": True})
                    command(cmd)
                write_json(out, command(cmd))
        time.sleep(0.01)


main()
