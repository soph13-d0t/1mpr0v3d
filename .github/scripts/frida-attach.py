"""Attach Frida to every process of the app and load hook.js into each one.

`frida -U -f <pkg>` instruments the main process only. This app declares
android:process=":DownloadService", ":CheckAppVersion", ":MediaScannerService" and
five more, and the downloader - the one code path that speaks the HTTPS the taps are
looking for - runs in :DownloadService. Run 53156513647 is the proof: the UI dump
showed "hook.js 100% | 19.7KB Completed" while every tap reported zero events,
because no hook existed in the process that did the transfer.

The app is attached to once it is running, and its other processes are caught by
spawn gating. Both are corrections from the failed runs: a script that reaches a
process before ART does never gets a Java bridge (run 53179415637 reported "no java
runtime" for 25s), and frida's process listing did not show the app at all in run
53185656471, so the pid comes from adb. A gated process stays frozen until it is
resumed, and is instrumented on its own thread.

Usage: frida-attach.py --package <pkg> --script hook.js [--wait 300] [--grace 2.0]
"""
import argparse
import glob
import os
import subprocess
import sys
import threading
import time

import frida

# the CLI passes qjs explicitly; with frida's "default" runtime a script gets
# console.log but its send() never reaches the host (run 53185656471)
RUNTIME = "qjs"

# what the agent can see in the target, so a missing Java bridge is diagnosable
PROBE = """send({
  arch: Process.arch,
  pointerSize: Process.pointerSize,
  threads: Process.enumerateThreads().length,
  modules: Process.enumerateModules().length,
  art: Process.findModuleByName("libart.so") === null ? "missing" : "mapped",
  java: (function () { try { return typeof Java; } catch (e) { return "unavailable"; } })()
});
"""


def java_bridge() -> str:
    """frida 17 keeps the Java bridge out of the agent: frida-tools carries it as an
    asset and the CLI evaluates bridges/java.js, binding `Java` to `bridge`. Without
    this prelude a script in a live app has no `Java` at all - "ReferenceError: 'Java'
    is not defined" in runs 53175661891 through 53186863358."""
    candidates = []
    try:
        import frida_tools
        candidates.append(os.path.join(os.path.dirname(frida_tools.__file__), "bridges", "java.js"))
    except Exception:
        pass
    candidates += glob.glob(os.path.join(sys.prefix, "**", "frida_tools", "bridges", "java.js"), recursive=True)
    candidates += glob.glob(os.path.expanduser("~/.local/lib/python*/site-packages/frida_tools/bridges/java.js"))
    for path in candidates:
        try:
            with open(path, encoding="utf-8") as fh:
                source = fh.read()
        except OSError:
            continue
        return '(function () {\n%s\nObject.defineProperty(globalThis, "Java", { value: bridge });\n})();\n' % source
    print("[!] java bridge asset not found, hooks will not see Java", flush=True)
    return ""


ATTACH_TIMEOUT = 45
PROBE_TIMEOUT = 30


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--package", required=True)
    ap.add_argument("--script", required=True)
    ap.add_argument("--wait", type=float, default=300.0,
                    help="seconds to wait for the app to be launched")
    ap.add_argument("--grace", type=float, default=2.0,
                    help="seconds a process gets to start its runtime before the hooks load")
    ap.add_argument("--seconds", type=float, default=0.0,
                    help="stop after this long; 0 runs until killed")
    args = ap.parse_args()

    with open(args.script, encoding="utf-8") as fh:
        source = java_bridge() + fh.read()

    claimed = set()
    claimed_lock = threading.Lock()

    def load(session, label, is_main):
        errors = []

        def on_message(message, _data):
            if message.get("type") == "error":
                # only the main process can fail the step; a helper process that
                # cannot host the script is reported, not fatal
                prefix = "frida: error: " if is_main else "[!] child script error: "
                errors.append(prefix + str(message.get("description") or message))
                print(errors[-1], flush=True)
            else:
                print("[!] " + str(message), flush=True)

        def on_detached(reason, *rest):
            # keeps the "Process crashed" / "Abort message" checks in dynamic-pass.sh
            print("[!] detached from " + label + ": " + str(reason), flush=True)
            if str(reason) == "crashed":
                print("[!] Process crashed (" + label + ")", flush=True)
                for arg in rest:
                    if arg:
                        print("[!] Abort message: " + str(arg), flush=True)

        script = session.create_script(source, name="hook", runtime=RUNTIME)
        script.set_log_handler(lambda level, text: print(text, flush=True))
        script.on("message", on_message)
        script.load()
        if errors:
            try:
                script.unload()
            except Exception:
                pass
            return None
        session.on("detached", on_detached)
        print("[*] hooks loaded into " + label, flush=True)
        return script

    def probe(session, label):
        report = {}

        def on_message(message, _data):
            if isinstance(message.get("payload"), dict):
                report.update(message["payload"])
            else:
                print("[!] probe " + label + ": " + str(message), flush=True)

        script = session.create_script(PROBE, name="probe", runtime=RUNTIME)
        script.on("message", on_message)
        try:
            script.load()
        finally:
            try:
                script.unload()
            except Exception:
                pass
        print("[*] %s: %s" % (label, report), flush=True)

    def timed(what, label, seconds, call):
        """Run a frida call with a deadline; frida has no timeout of its own."""
        box = {}

        def run():
            try:
                box["value"] = call()
            except Exception as exc:
                box["error"] = exc

        worker = threading.Thread(target=run, daemon=True)
        worker.start()
        worker.join(seconds)
        if worker.is_alive():
            print("[!] %s timed out after %ds in %s" % (what, seconds, label), flush=True)
            return None, "timeout"
        if "error" in box:
            print("[!] %s failed for %s: %s" % (what, label, box["error"]), flush=True)
            return None, "error"
        return box.get("value"), None

    def instrument(pid, label, is_main):
        with claimed_lock:
            if pid in claimed:
                return None
            claimed.add(pid)
        for attempt in range(4):
            time.sleep(args.grace if attempt == 0 else 1.0)
            session, problem = timed("attach", label, ATTACH_TIMEOUT,
                                     lambda: device.attach(pid))
            if session is None:
                # a dead pid usually fails the attach; when it hangs instead, the app
                # has restarted under a new pid, so look it up again
                if problem == "timeout":
                    fresh = adb_pid()
                    if fresh and fresh not in claimed:
                        print("[!] %s is unresponsive, %s now runs as %s"
                              % (pid, args.package, fresh), flush=True)
                        with claimed_lock:
                            claimed.add(fresh)
                        pid = fresh
                        label = "%s (pid %s)" % (args.package, pid)
                        continue
                return None
            if attempt == 0:
                timed("probe", label, PROBE_TIMEOUT, lambda: probe(session, label))
            script, _ = timed("load", label, PROBE_TIMEOUT,
                              lambda: load(session, label, is_main))
            if script is not None:
                return script
            print("[!] hooks rejected by " + label + ", retrying", flush=True)
            try:
                session.detach()
            except Exception:
                pass
        print("[!] could not install hooks in " + label, flush=True)
        return None

    def resume(pid):
        try:
            device.resume(pid)
        except Exception as exc:
            print("[!] resume failed for pid %s: %s" % (pid, exc), flush=True)

    seen = {"gated": 0, "app": 0}

    def on_spawn(spawn):
        seen["gated"] += 1
        label = "%s (pid %s)" % (spawn.identifier, spawn.pid)
        resume(spawn.pid)
        if spawn.identifier == args.package or spawn.identifier.startswith(args.package + ":"):
            seen["app"] += 1
            is_main = spawn.identifier == args.package
            threading.Thread(target=instrument, args=(spawn.pid, label, is_main),
                             daemon=True).start()

    def adb_pid():
        try:
            result = subprocess.run(["adb", "shell", "pidof", args.package],
                                    capture_output=True, text=True, timeout=30)
            pids = result.stdout.split()
            return int(pids[0]) if pids else None
        except Exception:
            return None

    def app_pid():
        deadline = time.time() + args.wait
        last_note = 0.0
        while time.time() < deadline:
            # adb first: frida's process listing did not show the app at all in run
            # 53185656471 while it was on screen and answering probes
            pid = adb_pid()
            if pid is not None:
                return pid
            try:
                return device.get_process(args.package).pid
            except Exception:
                pass
            if time.time() - last_note > 30:
                last_note = time.time()
                try:
                    names = [p.name for p in device.enumerate_processes()]
                except Exception as exc:
                    names = []
                    print("[!] process listing failed: " + str(exc), flush=True)
                print("[*] still waiting for %s (%d processes visible)"
                      % (args.package, len(names)), flush=True)
            time.sleep(1.0)
        return None

    device = frida.get_usb_device(timeout=30)
    try:
        print("[*] device: %s" % device.query_system_parameters(), flush=True)
    except Exception:
        pass
    pid = app_pid()
    if pid is None:
        print("::warning::%s never started within %ds" % (args.package, args.wait), flush=True)
        return 1
    print("[*] app process %s (pid %s)" % (args.package, pid), flush=True)

    script = instrument(pid, "%s (pid %s)" % (args.package, pid), True)

    # Gating follows the main attach: attaching while gating is on stalled the attach
    # for the whole run in 53199736262, and the downloader's service starts later than
    # this window anyway. frida 17 reports a gated process as "spawn-added";
    # "child-added" is the older name.
    for signal in ("spawn-added", "child-added"):
        try:
            device.on(signal, on_spawn)
        except Exception:
            pass
    try:
        device.enable_spawn_gating()
        print("[*] spawn gating on", flush=True)
    except Exception as exc:
        print("[!] spawn gating unavailable: " + str(exc), flush=True)

    # The driver owns the session for the whole run; dynamic-pass.sh kills it.
    deadline = time.time() + args.seconds if args.seconds else None
    last_note = 0.0
    try:
        while deadline is None or time.time() < deadline:
            time.sleep(0.5)
            if time.time() - last_note > 60:
                last_note = time.time()
                print("[*] gated spawns: %d (app %d)" % (seen["gated"], seen["app"]),
                      flush=True)
    except KeyboardInterrupt:
        pass
    finally:
        try:
            device.disable_spawn_gating()
        except Exception:
            pass
        if script is not None:
            try:
                script.unload()
            except Exception:
                pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
