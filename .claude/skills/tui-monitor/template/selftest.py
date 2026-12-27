#!/usr/bin/env python3
"""Self-test for tuimon. Standard library only.

    python3 selftest.py                 local checks
    python3 selftest.py user@host       also check one remote host

Checks:
  1. --once prints one frame at 60, 100 and 180 columns, every line fits the
     width, and the frame names the sections.
  2. A full-screen run in a pseudo-terminal draws, quits on q with exit 0, and
     restores the terminal (leaves the alternate screen, shows the cursor).
  3. No collector process is left running afterwards, locally or on the remote.
  4. Windows collector is read-only (no WMI/CIM, no write cmdlets) and fits
     cmd.exe's 8,191-character command-line limit when base64-encoded.
  5. Windows samples and host specs (aliases, windows: prefix, option guard)
     render and parse cleanly across 60, 100 and 180 columns.
"""
import importlib.util
import os
import re
import select
import signal
import struct
import subprocess
import sys
import time

try:
    import pty
except ImportError:
    pty = None

NAME = "tuimon"
HERE = os.path.dirname(os.path.abspath(__file__))
MONITOR = os.path.join(HERE, NAME + ".py")
COLLECTOR = os.path.join(HERE, "collector.py")
WIN_COLLECTOR = os.path.join(HERE, "collector-windows.ps1")
ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]|\x1b\][^\x07]*\x07")
FAILS = []


def check(ok, what):
    print(("ok   " if ok else "FAIL ") + what)
    if not ok:
        FAILS.append(what)


def load_monitor():
    spec = importlib.util.spec_from_file_location("tuimon_mod", MONITOR)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def once(cols, extra):
    env = dict(os.environ, COLUMNS=str(cols))
    r = subprocess.run([sys.executable, MONITOR, "--once"] + extra, capture_output=True, text=True,
                       env=env, timeout=60)
    lines = [ANSI.sub("", ln) for ln in r.stdout.splitlines()]
    widest = max((len(ln) for ln in lines), default=0)
    check(r.returncode == 0, "--once exits 0 at %d columns" % cols)
    check(widest <= max(60, cols), "--once at %d columns: widest line %d fits" % (cols, widest))
    check(all(s in r.stdout for s in ("MACHINES", "CPU", "MEMORY", "DISK")), "--once at %d columns names the sections" % cols)


def pty_run(extra, cols=120, rows=40):
    if pty is None:
        check(True, "pty run skipped on Windows (no POSIX pty)")
        return
    pid, fd = pty.fork()
    if pid == 0:
        os.environ["COLUMNS"], os.environ["LINES"] = str(cols), str(rows)
        os.execv(sys.executable, [sys.executable, MONITOR] + extra)
    import fcntl
    import termios
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
    buf, start, sent = b"", time.time(), False
    status = None
    while time.time() - start < 40:
        if select.select([fd], [], [], 0.3)[0]:
            try:
                chunk = os.read(fd, 65536)
            except OSError:
                chunk = b""
            buf += chunk
        if not sent and b"MEMORY" in buf and time.time() - start > 3:
            os.write(fd, b"q")
            sent = True
        done, st = os.waitpid(pid, os.WNOHANG)
        if done:
            status = st
            break
    if status is None:
        os.kill(pid, signal.SIGKILL)
        os.waitpid(pid, 0)
    try:
        while select.select([fd], [], [], 0.1)[0]:
            more = os.read(fd, 65536)
            if not more:
                break
            buf += more
    except OSError:
        pass
    check(sent, "pty run drew a frame")
    check(status is not None and os.WIFEXITED(status) and os.WEXITSTATUS(status) == 0, "pty run quit on q with exit 0")
    check(b"\x1b[?1049l" in buf and b"\x1b[?25h" in buf, "pty run restored the terminal")


def leftovers(remote):
    if sys.platform == "win32":
        return
    time.sleep(1.5)
    ps = subprocess.run(["ps", "-Ao", "pid=,command="], capture_output=True, text=True).stdout
    mine = [ln for ln in ps.splitlines() if COLLECTOR in ln]
    check(not mine, "no local collector left running")
    if remote:
        r = subprocess.run(["ssh", "-o", "BatchMode=yes", "--", remote, "ps -Ao command= | grep -c '[p]ython3 -u -' || true"],
                           capture_output=True, text=True, timeout=30)
        check(r.stdout.strip() in ("0", ""), "no collector left running on %s" % remote)


def windows_and_parsing_checks():
    mod = load_monitor()
    check(os.path.isfile(WIN_COLLECTOR), "collector-windows.ps1 exists")
    with open(WIN_COLLECTOR, encoding="utf-8") as f:
        ps_src = f.read()
    # Strip comment lines before checking cmdlets.
    code_only = "\n".join(ln for ln in ps_src.splitlines() if not ln.lstrip().startswith("#"))
    forbidden = ("Set-", "New-Item", "Remove-Item", "Stop-Process", "Restart-", "Out-File",
                 "Add-Content", "Get-CimInstance", "Get-WmiObject")
    bad = [tok for tok in forbidden if tok.lower() in code_only.lower()]
    check(not bad, "collector-windows.ps1 has no write or WMI/CIM cmdlets (%s)" % (", ".join(bad) or "clean"))
    encoded = mod.encode_windows_collector(2, WIN_COLLECTOR)
    cmd_len = len("powershell -NoProfile -NonInteractive -EncodedCommand ") + len(encoded)
    check(cmd_len < 8000, "collector-windows.ps1 EncodedCommand length %d fits cmd.exe limit" % cmd_len)

    # Host spec parsing
    check(mod.parse_host_spec("user@studio-box  Mac Studio") == ("user@studio-box", "Mac Studio", False),
          "parse_host_spec parses alias")
    check(mod.parse_host_spec("windows:me@winbox  Build PC # comment") == ("me@winbox", "Build PC", True),
          "parse_host_spec parses windows: prefix and label")
    check(mod.parse_host_spec("-oProxyCommand=evil") is None and mod.parse_host_spec("windows:-bad") is None,
          "parse_host_spec rejects leading dash options")

    # Render normal + degraded Windows samples across widths
    h1 = mod.Host("me@winbox", label="Windows Box", is_win=True)
    h1.state, h1.seen = "live", time.time()
    h1.s = {
        "host": "WIN-BUILD", "os": "Windows 11 Pro 10.0", "ncpu": 16, "t": 999999999.0, "up": 7200,
        "load": [0, 0, 0], "queue": 2, "cpu": 42.5,
        "mem": {"total": 32 * 1024**3, "used": 14 * 1024**3},
        "disk": {"total": 1000 * 1024**3, "free": 420 * 1024**3},
        "top": [{"n": "cargo", "cpu": 88.2, "rss": 512 * 1024**2, "c": 2}],
        "err": None,
    }
    h1.h["cpu"].append(42.5)
    h1.h["mem"].append(43.8)
    h2 = mod.Host("me@winbox2", label="Win Limited", is_win=True)
    h2.state, h2.seen = "live", time.time()
    h2.s = {
        "host": "WIN-LIM", "os": "Windows", "ncpu": 8, "t": 999999999.0, "up": 0,
        "load": [0, 0, 0], "queue": None, "cpu": None,
        "mem": {"total": 16 * 1024**3, "used": 8 * 1024**3},
        "disk": {"total": 500 * 1024**3, "free": 200 * 1024**3},
        "top": [], "err": "perf counters not readable",
    }
    h2.h["mem"].append(50.0)
    for cols in (60, 100, 180):
        lines = [ANSI.sub("", ln) for ln in mod.frame([h1, h2], 2.0, cols, 0)]
        widest = max((len(ln) for ln in lines), default=0)
        joined = "\n".join(lines)
        check(widest <= max(60, cols), "Windows frame fits %d columns (widest %d)" % (cols, widest))
        check("queue" in joined and "n/a" in joined, "Windows frame shows queue and n/a fallback at %d cols" % cols)


def main():
    remote = [a for a in sys.argv[1:] if not a.startswith("-")][:1]
    extra = remote if remote else ["--local"]
    windows_and_parsing_checks()
    for cols in (60, 100, 180):
        once(cols, extra)
    pty_run(extra)
    leftovers(remote[0] if remote else None)
    print("\n%s" % ("all checks passed" if not FAILS else "%d check(s) failed" % len(FAILS)))
    return 1 if FAILS else 0


if __name__ == "__main__":
    sys.exit(main())
