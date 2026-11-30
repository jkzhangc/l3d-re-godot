"""Serial collision, fire-supply and special animation/spit regression; never writes player saves."""
from pathlib import Path
import json
import os
import queue
import re
import socket
import subprocess
import threading
import time
from run_network_player_motion_dual_check import persistent_snapshot

ROOT = Path(__file__).resolve().parents[1]
GODOT = os.environ.get("GODOT_BIN", "D:/Godot_v4.6.3-stable_win64.exe/Godot_v4.6.3-stable_win64_console.exe")
LOGS = ROOT / ".workbuddy/tmp"
BAD = re.compile(r"SCRIPT ERROR:|ERROR:|CHECK FAIL|ObjectDB instances leaked")


def main():
    before = persistent_snapshot()
    report = {"persistent_unchanged": False, "local": {}, "dual": {}}
    processes, threads, output = {}, [], {"host": [], "client": []}
    events = queue.Queue()
    try:
        local = subprocess.run([GODOT, "--headless", "--path", str(ROOT),
                                "res://tools/prison_special_check.tscn", "--quit-after", "1500"],
                               cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                               encoding="utf-8", errors="replace", timeout=60)
        (LOGS / "prison_special_check.log").write_text(local.stdout, encoding="utf-8")
        marks = re.findall(r"^PRISON_SPECIAL_COMPLETE checks=(\d+) failures=0$", local.stdout, re.M)
        passes = len(re.findall(r"^PRISON_SPECIAL PASS ", local.stdout, re.M))
        if local.returncode or BAD.search(local.stdout) or len(marks) != 1 or int(marks[0]) != passes or passes < 95:
            raise RuntimeError("local regression failed; see prison_special_check.log")
        report["local"] = {"checks": passes, "failures": 0}
        print(f"PRISON_SPECIAL_LOCAL_RESULT PASS checks={passes}", flush=True)
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
            sock.bind(("127.0.0.1", 0))
            port = sock.getsockname()[1]

        def start(role):
            p = subprocess.Popen([GODOT, "--headless", "--path", str(ROOT),
                                  "res://tools/prison_special_dual_check.tscn", "--quit-after", "4000", "--",
                                  "--role=" + role, "--port=" + str(port)], cwd=ROOT,
                                 stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                 encoding="utf-8", errors="replace")
            processes[role] = p

            def collect():
                for line in p.stdout:
                    output[role].append(line)
                    events.put((role, line))
                events.put((role, None))
            t = threading.Thread(target=collect, daemon=True)
            threads.append(t)
            t.start()

        start("host")
        deadline = time.monotonic() + 65
        completed = set()
        while len(completed) < 2:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError("ENet prison/special regression deadline")
            role, line = events.get(timeout=remaining)
            if line is None:
                completed.add(role)
                if role == "host" and "client" not in processes:
                    raise RuntimeError("host exited before readiness")
                continue
            if "PRISON_SPECIAL_DUAL_" in line or BAD.search(line):
                print(role + ": " + line.rstrip(), flush=True)
            if BAD.search(line):
                raise RuntimeError(role + " emitted engine/script errors")
            if role == "host" and "PRISON_SPECIAL_DUAL_HOST_READY" in line and "client" not in processes:
                start("client")
        for role, p in processes.items():
            p.wait(timeout=5)
            text = "".join(output[role])
            matches = re.findall(rf"^PRISON_SPECIAL_DUAL_COMPLETE role={role} checks=(\d+) failures=0$", text, re.M)
            passes = len(re.findall(rf"^PRISON_SPECIAL_DUAL_CHECK PASS role={role} ", text, re.M))
            minimum = 13 if role == "host" else 22
            if p.returncode or BAD.search(text) or len(matches) != 1 or int(matches[0]) != passes or passes < minimum:
                raise RuntimeError(role + " dual validation failed")
            report["dual"][role] = {"checks": passes, "failures": 0}
        print("PRISON_SPECIAL_DUAL_RESULT PASS real_ENet=true", flush=True)
    finally:
        for p in processes.values():
            if p.poll() is None:
                p.terminate()
        for p in processes.values():
            try:
                p.wait(timeout=5)
            except subprocess.TimeoutExpired:
                p.kill()
                p.wait(timeout=5)
        for t in threads:
            t.join(timeout=2)
        for role, lines in output.items():
            (LOGS / ("prison_special_dual_" + role + ".log")).write_text("".join(lines), encoding="utf-8")
        after = persistent_snapshot()
        report["persistent_unchanged"] = before == after
        (LOGS / "prison_special_report.json").write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
        if before != after:
            raise RuntimeError("persistent config/achievements/save files changed; do not overwrite user files")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
