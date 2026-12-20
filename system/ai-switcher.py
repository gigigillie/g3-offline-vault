#!/usr/bin/env python3
"""Offline Vault - in-page AI model switcher for Sally (macOS & Linux).

Listens ONLY on 127.0.0.1 (default port 8093). Reached by the assistant page
through Caddy:  /api/ai-control/status  and  /api/ai-control/switch.

Security model:
  * Bound strictly to 127.0.0.1.
  * The only thing a request may choose is a tier name from the fixed allowlist
    {"tiny", "small", "large"}. File paths, model names and command-line
    arguments are never taken from HTTP; the .gguf path is always resolved by
    scanning <root>/models/<tier>/*.gguf on disk.
  * Host header must be a loopback name (blocks DNS-rebinding).
  * POST /switch must be Content-Type: application/json (forces a CORS
    preflight for cross-site browser requests, which is never granted), and a
    browser Origin header, if present, must be the Vault's own origin.
  * Uses only the Python 3 standard library.
"""

import argparse
import glob
import json
import os
import re
import signal
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

TIERS = ("tiny", "small", "large")  # fixed allowlist, in display order
TIER_LABELS = {"tiny": "lightweight", "small": "standard", "large": "larger"}  # state.js aiLabel
UI_LABELS = {"tiny": "Tiny \u00b7 1B (fastest)", "small": "Small \u00b7 3B (balanced)", "large": "Large \u00b7 4B (smartest)"}
MAX_BODY = 1024
HEALTH_TIMEOUT = 1.5
START_TIMEOUT = 90.0
TERM_GRACE = 3.0


def log(msg):
    try:
        sys.stderr.write("[ai-switcher] %s\n" % msg)
        sys.stderr.flush()
    except Exception:
        pass


def size_label(n):
    if n >= 1024 ** 3:
        return "%.1f GB" % (n / float(1024 ** 3))
    return "%d MB" % int(round(n / float(1024 ** 2)))


class Switcher(object):
    def __init__(self, root, ai_port, os_name, ram_gb, initial_tier, threads):
        self.root = os.path.abspath(root)
        self.ai_port = ai_port
        self.os_name = os_name
        self.ram_gb = ram_gb
        self.threads = threads
        self.llama = os.path.join(self.root, "bin", "llamafile.exe")
        self.state_path = os.path.join(self.root, "system", "state.js")
        self.lock = threading.Lock()
        self.switching = False
        self.shutting_down = False
        self.child = None            # Popen of the llamafile this switcher spawned
        self.active_tier = initial_tier if initial_tier in TIERS else "off"
        self.target_tier = None
        self.last_error = None
        self.ever_ready = False      # the current llamafile answered at least once
        self.started_at = time.time()

    # ---------- models on disk ----------
    def model_for(self, tier):
        if tier not in TIERS:
            return None
        files = sorted(f for f in glob.glob(os.path.join(self.root, "models", tier, "*.gguf")) if os.path.isfile(f))
        return files[0] if files else None

    def available(self):
        out = []
        for t in TIERS:
            m = self.model_for(t)
            if m:
                try:
                    sz = os.path.getsize(m)
                except OSError:
                    sz = 0
                out.append({"tier": t, "label": UI_LABELS[t], "model": os.path.basename(m), "sizeLabel": size_label(sz)})
        return out

    def model_name(self, tier):
        m = self.model_for(tier) if tier in TIERS else None
        return os.path.basename(m) if m else ""

    # ---------- health ----------
    def healthy(self):
        for path in ("/health", "/v1/models"):
            try:
                req = urllib.request.Request("http://127.0.0.1:%d%s" % (self.ai_port, path))
                with urllib.request.urlopen(req, timeout=HEALTH_TIMEOUT) as r:
                    if r.status == 200:
                        return True
            except urllib.error.HTTPError as e:
                # llamafile answers 503 on /health while the model is still loading.
                if path == "/v1/models" and e.code == 200:
                    return True
            except Exception:
                pass
        return False

    # ---------- process discovery / termination ----------
    def _llama_pids_on_port(self):
        """PIDs of llamafile processes (started by the launcher or by us) serving our AI port."""
        pids = set()
        try:
            out = subprocess.run(["ps", "-axo", "pid=,command="], stdout=subprocess.PIPE,
                                 stderr=subprocess.DEVNULL, timeout=5).stdout.decode("utf-8", "replace")
        except Exception:
            return pids
        port_re = re.compile(r"--port[ =]%d(\s|$)" % self.ai_port)
        comms = {}
        if sys.platform.startswith("linux"):
            for name in os.listdir("/proc"):
                if name.isdigit():
                    try:
                        with open("/proc/%s/comm" % name) as f:
                            comms[int(name)] = f.read().strip()
                    except OSError:
                        pass
        for line in out.splitlines():
            line = line.strip()
            if not line:
                continue
            pid_s, _, cmd = line.partition(" ")
            try:
                pid = int(pid_s)
            except ValueError:
                continue
            if pid == os.getpid():
                continue
            if ("llamafile" in cmd or "llamafile" in comms.get(pid, "")) and "--server" in cmd and port_re.search(cmd):
                pids.add(pid)
        return pids

    def _listeners_on_port(self):
        """PIDs listening on 127.0.0.1:<ai_port> (best effort; lsof exists on macOS and most Linux)."""
        pids = set()
        try:
            out = subprocess.run(["lsof", "-nP", "-t", "-iTCP@127.0.0.1:%d" % self.ai_port, "-sTCP:LISTEN"],
                                 stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=5).stdout.decode()
            for tok in out.split():
                try:
                    pids.add(int(tok))
                except ValueError:
                    pass
            return pids
        except Exception:
            pass
        # Linux fallback without lsof: ss -ltnpH (iproute2, present on virtually all Linux)
        try:
            out = subprocess.run(["ss", "-ltnpH", "sport = :%d" % self.ai_port], stdout=subprocess.PIPE,
                                 stderr=subprocess.DEVNULL, timeout=5).stdout.decode()
            for m in re.finditer(r"pid=(\d+)", out):
                pids.add(int(m.group(1)))
            if pids:
                return pids
        except Exception:
            pass
        # Last resort: map listening socket inode -> pid via /proc
        if sys.platform.startswith("linux"):
            inodes = set()
            for fn in ("/proc/net/tcp", "/proc/net/tcp6"):
                try:
                    with open(fn) as f:
                        next(f)
                        for line in f:
                            parts = line.split()
                            if len(parts) > 9 and parts[3] == "0A":
                                if int(parts[1].split(":")[1], 16) == self.ai_port:
                                    inodes.add(parts[9])
                except Exception:
                    pass
            if inodes:
                for name in os.listdir("/proc"):
                    if not name.isdigit():
                        continue
                    try:
                        for fd in os.listdir("/proc/%s/fd" % name):
                            try:
                                tgt = os.readlink("/proc/%s/fd/%s" % (name, fd))
                            except OSError:
                                continue
                            if tgt.startswith("socket:[") and tgt[8:-1] in inodes:
                                pids.add(int(name))
                    except OSError:
                        continue
        return pids

    def _is_llamafile(self, pid):
        try:
            out = subprocess.run(["ps", "-o", "command=", "-p", str(pid)], stdout=subprocess.PIPE,
                                 stderr=subprocess.DEVNULL, timeout=5).stdout.decode("utf-8", "replace")
        except Exception:
            return False
        if "llamafile" in out:
            return True
        try:
            with open("/proc/%d/comm" % pid) as f:
                if "llamafile" in f.read():
                    return True
        except Exception:
            pass
        # llamafile re-executes itself from a cached copy; accept a listener owned by our llama binary name
        try:
            exe = os.readlink("/proc/%d/exe" % pid)
            if "llamafile" in exe:
                return True
        except Exception:
            pass
        return False

    @staticmethod
    def _alive(pid):
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return False
        except PermissionError:
            return True
        # zombies count as dead
        try:
            with open("/proc/%d/stat" % pid) as f:
                if f.read().rsplit(")", 1)[1].split()[0] == "Z":
                    return False
        except Exception:
            pass
        return True

    def llama_running(self):
        if self.child is not None and self.child.poll() is None:
            return True
        if self._llama_pids_on_port():
            return True
        return any(self._is_llamafile(p) for p in self._listeners_on_port())

    def stop_llama(self):
        pids = set(self._llama_pids_on_port())
        if self.child is not None and self.child.poll() is None:
            pids.add(self.child.pid)
        for p in self._listeners_on_port():
            if self._is_llamafile(p):
                pids.add(p)
        pids.discard(os.getpid())
        for p in pids:
            try:
                os.kill(p, signal.SIGTERM)
            except OSError:
                pass
        deadline = time.time() + TERM_GRACE
        while time.time() < deadline and any(self._alive(p) for p in pids):
            time.sleep(0.1)
        for p in pids:
            if self._alive(p):
                try:
                    os.kill(p, signal.SIGKILL)
                except OSError:
                    pass
        if self.child is not None:
            try:
                self.child.wait(timeout=2)
            except Exception:
                pass
            self.child = None
        # make sure the port is actually free before starting the next model
        deadline = time.time() + 3
        while time.time() < deadline and self._listeners_on_port():
            time.sleep(0.1)
        return pids

    def start_llama(self, model_path):
        self.child = subprocess.Popen(
            ["sh", self.llama, "--server", "--host", "127.0.0.1", "--port", str(self.ai_port),
             "-m", model_path, "-c", "4096", "-t", str(self.threads)],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            cwd=self.root, start_new_session=True)

    # ---------- state.js ----------
    def write_state(self, tier):
        label = TIER_LABELS.get(tier, "none")
        model = self.model_name(tier)
        text = "window.VAULT_STATE = { ramGB: %s, ai: '%s', aiLabel: '%s', model: '%s', os: '%s' };\n" % (
            ("%.1f" % self.ram_gb) if isinstance(self.ram_gb, float) else self.ram_gb, tier if tier in TIERS else "off", label, model.replace("'", ""), self.os_name)
        tmp = self.state_path + ".tmp"
        try:
            with open(tmp, "w") as f:
                f.write(text)
            os.replace(tmp, self.state_path)
        except OSError:
            try:
                os.remove(tmp)
            except OSError:
                pass

    # ---------- status ----------
    def status(self):
        with self.lock:
            switching = self.switching
            active = self.active_tier
            target = self.target_tier
            err = self.last_error
        avail = self.available()
        if switching:
            st = "switching"
        else:
            ok = self.healthy()
            if ok:
                st = "ready"
                with self.lock:
                    self.ever_ready = True
                    if self.last_error and self.active_tier in TIERS:
                        self.last_error = None
                err = None
            elif err:
                st = "error"
            elif active not in TIERS:
                st = "off"
            elif self.llama_running():
                st = "starting"
            else:
                st = "error"
                err = "The assistant stopped unexpectedly."
        return {
            "activeTier": active,
            "activeModel": self.model_name(active),
            "status": st,
            "targetTier": target if switching else None,
            "error": err,
            "ramGB": self.ram_gb,
            "available": avail,
        }

    # ---------- switching ----------
    def request_switch(self, tier):
        """Returns (http_code, payload)."""
        if tier not in TIERS:
            return 400, {"ok": False, "error": "tier must be one of: tiny, small, large"}
        model = self.model_for(tier)
        if not model:
            return 400, {"ok": False, "error": "That model is not installed on this drive."}
        if not os.path.isfile(self.llama):
            return 500, {"ok": False, "error": "Assistant program (bin/llamafile.exe) not found."}
        with self.lock:
            if self.switching:
                return 409, {"ok": False, "error": "A model switch is already in progress."}
            if tier == self.active_tier and self.healthy():
                return 200, {"ok": True, "status": "ready", "targetTier": tier}
            self.switching = True
            self.target_tier = tier
            self.last_error = None
        t = threading.Thread(target=self._do_switch, args=(tier, model), daemon=True)
        t.start()
        return 200, {"ok": True, "status": "switching", "targetTier": tier}

    def _do_switch(self, tier, model):
        try:
            self.stop_llama()
            if self.shutting_down:
                return
            self.start_llama(model)
            deadline = time.time() + START_TIMEOUT
            ready = False
            failure = None
            while time.time() < deadline:
                if self.shutting_down:
                    return
                if self.healthy():
                    ready = True
                    break
                if self.child is not None and self.child.poll() is not None:
                    failure = "The %s model failed to start (assistant exited)." % tier
                    break
                time.sleep(0.5)
            if not ready and not failure:
                failure = "The %s model did not become ready within %d seconds." % (tier, int(START_TIMEOUT))
                self.stop_llama()
            with self.lock:
                if ready:
                    self.active_tier = tier
                    self.last_error = None
                    self.ever_ready = True
                else:
                    self.active_tier = "off"
                    self.last_error = failure
            if ready:
                self.write_state(tier)
            log("switch to %s: %s" % (tier, "ready" if ready else failure))
        except Exception as e:  # never leave the flag stuck
            with self.lock:
                self.last_error = "Model switch failed: %s" % (type(e).__name__,)
            log("switch error: %r" % (e,))
        finally:
            with self.lock:
                self.switching = False
                self.target_tier = None

    def shutdown(self):
        self.shutting_down = True
        # Stop llamafile processes we spawned; also stop one we started that is still loading.
        try:
            if self.child is not None:
                self.stop_llama()
        except Exception:
            pass


SWITCHER = None


class Handler(BaseHTTPRequestHandler):
    server_version = "VaultAISwitch/1"
    sys_version = ""

    def log_message(self, fmt, *args):
        pass

    def _send(self, code, obj):
        body = json.dumps(obj).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def _host_ok(self):
        host = (self.headers.get("Host") or "").strip().lower()
        name = host.rsplit(":", 1)[0] if ":" in host and not host.endswith("]") else host
        return name in ("127.0.0.1", "localhost", "[::1]")

    def _origin_ok(self):
        origin = self.headers.get("Origin")
        if origin is None:
            return True
        o = origin.strip().lower()
        return bool(re.match(r"^http://(127\.0\.0\.1|localhost)(:\d{1,5})?$", o))

    def _path(self):
        return self.path.split("?", 1)[0]

    def do_GET(self):
        if not self._host_ok():
            return self._send(403, {"ok": False, "error": "forbidden host"})
        if self._path() == "/switch":
            return self._send(400, {"ok": False, "error": "POST required"})
        if self._path() != "/status":
            return self._send(404, {"ok": False, "error": "not found"})
        return self._send(200, SWITCHER.status())

    def do_POST(self):
        if not self._host_ok() or not self._origin_ok():
            return self._send(403, {"ok": False, "error": "forbidden"})
        if self._path() != "/switch":
            return self._send(404, {"ok": False, "error": "not found"})
        ctype = (self.headers.get("Content-Type") or "").split(";")[0].strip().lower()
        if ctype != "application/json":
            return self._send(400, {"ok": False, "error": "Content-Type must be application/json"})
        try:
            length = int(self.headers.get("Content-Length") or "0")
        except ValueError:
            length = -1
        if length <= 0 or length > MAX_BODY:
            return self._send(400, {"ok": False, "error": "invalid body"})
        raw = self.rfile.read(length)
        try:
            data = json.loads(raw.decode("utf-8"))
        except Exception:
            return self._send(400, {"ok": False, "error": "invalid JSON"})
        if not isinstance(data, dict) or not isinstance(data.get("tier"), str):
            return self._send(400, {"ok": False, "error": "tier must be one of: tiny, small, large"})
        tier = data["tier"]
        if tier not in TIERS:
            return self._send(400, {"ok": False, "error": "tier must be one of: tiny, small, large"})
        code, payload = SWITCHER.request_switch(tier)
        return self._send(code, payload)

    def _reject_method(self):
        if not self._host_ok():
            return self._send(403, {"ok": False, "error": "forbidden host"})
        p = self._path()
        if p == "/switch":
            return self._send(400, {"ok": False, "error": "POST required"})
        if p == "/status":
            return self._send(405, {"ok": False, "error": "GET required"})
        return self._send(404, {"ok": False, "error": "not found"})

    do_PUT = do_DELETE = do_PATCH = do_HEAD = do_OPTIONS = _reject_method


class Server(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True


def main():
    global SWITCHER
    default_port = 8093
    try:
        default_port = int(os.environ.get("VAULT_SWITCH_PORT", "8093"))
    except ValueError:
        pass
    ap = argparse.ArgumentParser(description="Offline Vault AI model switcher (127.0.0.1 only)")
    ap.add_argument("--root", required=True)
    ap.add_argument("--ai-port", type=int, default=8092)
    ap.add_argument("--port", type=int, default=default_port)
    ap.add_argument("--os", choices=("mac", "linux"), default="linux" if sys.platform.startswith("linux") else "mac")
    ap.add_argument("--ram-gb", default="0")
    ap.add_argument("--initial-tier", default="off")
    ap.add_argument("--threads", type=int, default=0)
    args = ap.parse_args()

    try:
        ram = round(float(args.ram_gb), 1)
    except ValueError:
        ram = 0
    threads = args.threads if args.threads > 0 else max(1, (os.cpu_count() or 2) - 1)
    SWITCHER = Switcher(args.root, args.ai_port, args.os, ram, args.initial_tier, threads)

    try:
        httpd = Server(("127.0.0.1", args.port), Handler)
    except OSError as e:
        log("cannot listen on 127.0.0.1:%d: %s" % (args.port, e))
        return 1

    stopping = {"flag": False}

    def _stop(signum, frame):
        # The launcher may signal us twice (kill PID, then pkill); ignore repeats so
        # cleanup of the llamafile we spawned is never interrupted.
        if stopping["flag"]:
            return
        stopping["flag"] = True
        raise SystemExit(0)

    signal.signal(signal.SIGTERM, _stop)
    signal.signal(signal.SIGINT, _stop)
    log("listening on 127.0.0.1:%d (vault %s, initial tier %s)" % (args.port, SWITCHER.root, SWITCHER.active_tier))
    try:
        httpd.serve_forever(poll_interval=0.3)
    except (SystemExit, KeyboardInterrupt):
        pass
    finally:
        httpd.server_close()
        SWITCHER.shutdown()
        log("stopped")
    return 0


if __name__ == "__main__":
    sys.exit(main())
