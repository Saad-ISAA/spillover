import Foundation

/// The small program the gateway's service runs (`delegate/gateway_launcher.py`, with the gateway's
/// own Python). It reads keys.env itself when it starts LiteLLM, so no key is ever in a unit file,
/// a plist or an argument; keeps `gateway.log` (appended, rotated, keys taken out, a line for every
/// start, stop and exit); and restarts LiteLLM when it ends or stops answering. The service manager
/// in turn restarts the launcher. `GatewayService` and the detached start both run this one.
enum GatewayLauncher {
    static let fileName = "gateway_launcher.py"

    /// Raise it whenever `script` or the service definitions change: a service with an older number
    /// is rewritten and restarted on the next start; a newer one is left alone, so two versions of
    /// Spillover on one machine do not take turns restarting it.
    static let revision = 2

    static let script = #"""
        """Written by Spillover: runs the delegate gateway, keeps its log and restarts it.

        Keys are read from keys.env beside this file each time the gateway starts, and go only into the
        gateway's environment.
        """
        import argparse, datetime, http.client, json, os, select, signal, stat, subprocess, sys, threading, time

        FOLDER = os.path.dirname(os.path.abspath(__file__))
        LITELLM = os.path.join(FOLDER, "venv", "bin", "litellm")
        CONFIG = os.path.join(FOLDER, "litellm.yaml")
        KEYS = os.path.join(FOLDER, "keys.env")
        STATE = os.path.join(FOLDER, "gateway-state.json")
        REASON = os.path.join(FOLDER, "gateway-stop-reason")
        MARK = b"[redacted]"


        def arguments():
            p = argparse.ArgumentParser()
            p.add_argument("port", type=int)
            p.add_argument("--rev", default="0")
            p.add_argument("--by", default="nothing")
            p.add_argument("--poll", type=float, default=15)      # seconds between health checks
            p.add_argument("--misses", type=int, default=3)       # failed checks in a row that mean it hangs
            p.add_argument("--grace", type=float, default=120)    # seconds it may take to answer at first
            p.add_argument("--backoff", type=float, default=1)    # first wait before a restart; doubles
            p.add_argument("--settle", type=float, default=60)    # a run this long clears the backoff
            p.add_argument("--log-size", type=int, default=5 << 20)
            return p.parse_args()


        class Log:
            """gateway.log: appended, at most log-size bytes, with .1 to .3 kept."""

            def __init__(self, size):
                self.path = os.path.join(FOLDER, "gateway.log")
                self.size = size
                self.secrets = []
                self.lock = threading.Lock()

            def write(self, data):
                for s in self.secrets:
                    data = data.replace(s, MARK)
                try:
                    with self.lock:
                        if os.path.exists(self.path) and os.path.getsize(self.path) + len(data) > self.size:
                            for n in (2, 1):
                                if os.path.exists("%s.%d" % (self.path, n)):
                                    os.replace("%s.%d" % (self.path, n), "%s.%d" % (self.path, n + 1))
                            os.replace(self.path, self.path + ".1")
                        fd = os.open(self.path, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o600)
                        try:
                            os.fchmod(fd, 0o600)
                            os.write(fd, data)
                        finally:
                            os.close(fd)
                except OSError:
                    pass  # a full disk must not stop the gateway

            def say(self, text):
                now = datetime.datetime.now().astimezone().isoformat(timespec="seconds")
                self.write(("%s [gateway] %s\n" % (now, text)).encode())


        def read_keys():
            info = os.stat(KEYS)
            if info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) & 0o077:
                raise RuntimeError("keys.env is not private to this user; run: chmod 600 " + KEYS)
            keys = {}
            with open(KEYS, encoding="utf-8") as f:
                for line in f:
                    line = line.strip()
                    if line.startswith("export "):
                        line = line[7:].strip()
                    if not line or line.startswith("#") or "=" not in line:
                        continue
                    name, value = (part.strip() for part in line.split("=", 1))
                    if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
                        value = value[1:-1]
                    if name:
                        keys[name] = value
            return keys


        def how_it_ended(code):
            if code < 0:
                try:
                    name = signal.Signals(-code).name
                except ValueError:
                    name = "signal %d" % -code
                return "killed by %s (exit code %d)" % (name, 128 - code)
            return "exit code %d" % code


        def span(seconds):
            s = int(seconds)
            if s < 60:
                return "%ds" % s
            if s < 3600:
                return "%dm %ds" % (s // 60, s % 60)
            return "%dh %dm" % (s // 3600, s % 3600 // 60)


        class Launcher:
            def __init__(self, args):
                self.args = args
                self.log = Log(args.log_size)
                self.signal = None
                self.state = {}
                self.wake_read, self.wake_write = os.pipe()
                os.set_blocking(self.wake_write, False)
                for s in (signal.SIGTERM, signal.SIGINT):
                    signal.signal(s, self.on_signal)

            def on_signal(self, number, frame):
                self.signal = number
                self.wake()

            def wake(self):
                try:
                    os.write(self.wake_write, b"x")
                except OSError:
                    pass

            def wait(self, seconds):
                """Until a signal, the end of the gateway, or `seconds`."""
                ready, _, _ = select.select([self.wake_read], [], [], max(seconds, 0))
                if ready:
                    os.read(self.wake_read, 4096)

            def save(self, **changes):
                self.state.update(changes)
                temp = STATE + ".%d" % os.getpid()
                try:
                    fd = os.open(temp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
                    with os.fdopen(fd, "w") as f:
                        json.dump(self.state, f)
                    os.replace(temp, STATE)
                except OSError:
                    pass

            def restarted(self, why):
                self.save(lastRestart={"at": time.time(), "reason": why})

            # What the launcher before this one left behind.

            def take_over(self):
                try:
                    with open(STATE) as f:
                        before = json.load(f)
                except (OSError, ValueError):
                    before = None
                self.state = {"launcher": os.getpid(), "pid": None, "startedAt": None, "restarts": 0, "retryAt": None,
                              "lastRestart": (before or {}).get("lastRestart"), "stopped": False, "stopReason": None,
                              "by": self.args.by}
                self.log.say("launcher start: pid %d, revision %s, kept running by %s"
                             % (os.getpid(), self.args.rev, self.args.by))
                self.save()
                if before is None:
                    return
                if not before.get("stopped"):
                    why = "the launcher before this one (pid %s) was killed or the machine went down" % before.get("launcher")
                    self.log.say("exit: " + why + "; it logged no stop")
                    self.restarted(why)
                    self.stop_orphan(before.get("pid"))
                elif not (before.get("stopReason") or "").startswith("asked: stop"):
                    self.restarted(before.get("stopReason") or "unknown")

            def stop_orphan(self, pid):
                if not isinstance(pid, int) or pid <= 1:
                    return

                def alive():
                    out = subprocess.run(["ps", "-ww", "-o", "command=", "-p", str(pid)], stdout=subprocess.PIPE,
                                         stderr=subprocess.DEVNULL).stdout
                    # This folder's gateway, not another program or home that has the number now.
                    return (" %s --config %s " % (LITELLM, CONFIG)).encode() in b" " + out.strip() + b" "

                try:
                    if not alive():
                        return
                    self.log.say("stop: pid %d, left over from the launcher before this one" % pid)
                    os.kill(pid, signal.SIGTERM)
                    for _ in range(50):
                        if not alive():
                            return
                        time.sleep(0.2)
                    if alive():
                        os.kill(pid, signal.SIGKILL)
                except OSError:
                    pass

            # One run of the gateway.

            def answers(self):
                c = http.client.HTTPConnection("127.0.0.1", self.args.port, timeout=5)
                try:
                    c.request("GET", "/health/liveliness")
                    return c.getresponse().status == 200
                except (OSError, http.client.HTTPException):
                    return False
                finally:
                    c.close()

            def start(self):
                keys = read_keys()
                self.log.secrets = sorted((v.encode() for v in keys.values() if len(v) >= 4), key=len, reverse=True)
                env = dict(os.environ)
                env.update(keys)
                env["PYTHONPATH"] = os.pathsep.join(p for p in (FOLDER, env.get("PYTHONPATH")) if p)
                env["PYTHONUNBUFFERED"] = "1"
                child = subprocess.Popen(
                    [LITELLM, "--config", CONFIG, "--host", "127.0.0.1",
                     "--port", str(self.args.port)],
                    stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=env, cwd=FOLDER)
                self.log.say("start: gateway pid %d on 127.0.0.1:%d" % (child.pid, self.args.port))
                self.save(pid=child.pid, startedAt=time.time(), retryAt=None)

                def pump():
                    for line in child.stdout:
                        if b'"GET /health/liveliness HTTP/1.1" 200' not in line:
                            self.log.write(line)

                def wait():
                    child.wait()
                    self.wake()

                for job in (pump, wait):
                    threading.Thread(target=job, daemon=True).start()
                return child

            def end(self, child):
                """Stops the gateway: asks first, then insists."""
                child.terminate()
                try:
                    child.wait(10)
                except subprocess.TimeoutExpired:
                    self.log.say("stop: pid %d did not stop in 10s; killing it" % child.pid)
                    child.kill()
                    child.wait()

            def watch(self, child):
                """Returns why this run is over."""
                began = time.monotonic()
                answered = False
                misses = 0
                check = began + min(1, self.args.poll)
                while True:
                    self.wait(check - time.monotonic())
                    if self.signal is not None:
                        return "stopping"
                    code = child.poll()
                    ran = time.monotonic() - began
                    if code is not None:
                        why = "the gateway ended: " + how_it_ended(code)
                        self.log.say("exit: gateway pid %d, %s, after %s" % (child.pid, how_it_ended(code), span(ran)))
                        return why
                    if time.monotonic() < check:
                        continue
                    if self.answers():
                        if not answered:
                            self.log.say("up: answering %s after its start" % span(ran))
                        elif misses:
                            self.log.say("health: answering again")
                        answered, misses = True, 0
                    elif answered:
                        misses += 1
                        self.log.say("health: no answer on port %d (%d of %d), pid %d is alive"
                                     % (self.args.port, misses, self.args.misses, child.pid))
                    hung = misses >= self.args.misses
                    if hung or (not answered and ran > self.args.grace):
                        why = ("the port stopped answering while the process was alive" if hung
                               else "it did not answer within %s of starting" % span(self.args.grace))
                        self.log.say("stop: gateway pid %d, because %s" % (child.pid, why))
                        self.end(child)
                        self.log.say("exit: gateway pid %d, %s, after %s"
                                     % (child.pid, how_it_ended(child.returncode), span(time.monotonic() - began)))
                        return why
                    check = time.monotonic() + (self.args.poll if answered else min(1, self.args.poll))

            def stop_reason(self):
                try:
                    if time.time() - os.path.getmtime(REASON) < 120:
                        with open(REASON, encoding="utf-8") as f:
                            text = f.read(300).strip()
                        if text:
                            return text
                except OSError:
                    pass
                return "%s from outside Spillover (logout, shutdown or another program)" % signal.Signals(self.signal).name

            def run(self):
                self.take_over()
                failures = 0
                while True:
                    child = None
                    began = time.monotonic()
                    try:
                        child = self.start()
                        why = self.watch(child)
                    except (OSError, RuntimeError, ValueError) as e:
                        why = "the gateway could not be started: %s" % e
                        self.log.say(why)
                        if child is not None and child.poll() is None:
                            self.end(child)
                    if self.signal is None:
                        failures = 0 if time.monotonic() - began >= self.args.settle else failures + 1
                        delay = min(self.args.backoff * 2 ** min(max(failures - 1, 0), 10), 60)
                        self.log.say("restart: in %gs, because %s" % (delay, why))
                        self.save(pid=None, startedAt=None, retryAt=time.time() + delay,
                                  restarts=self.state["restarts"] + 1)
                        self.restarted(why)
                        until = time.monotonic() + delay
                        while self.signal is None and time.monotonic() < until:
                            self.wait(until - time.monotonic())
                    if self.signal is not None:
                        why = self.stop_reason()
                        self.log.say("stop: " + why)
                        if child is not None:
                            if child.poll() is None:
                                self.end(child)
                                self.log.say("exit: gateway pid %d, %s, after %s"
                                             % (child.pid, how_it_ended(child.returncode), span(time.monotonic() - began)))
                        self.save(pid=None, startedAt=None, retryAt=None, stopped=True, stopReason=why)
                        self.log.say("launcher exit: pid %d, exit code 0" % os.getpid())
                        return 0


        if __name__ == "__main__":
            os.umask(0o077)
            args = arguments()
            launcher = Launcher(args)
            try:
                sys.exit(launcher.run())
            except Exception as e:
                launcher.log.say("launcher exit: pid %d, exit code 1, %s: %s" % (os.getpid(), type(e).__name__, e))
                sys.exit(1)

        """#
}
