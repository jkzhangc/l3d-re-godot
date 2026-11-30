#!/usr/bin/env python3
"""Run isolated real-ENet support replacement and death barrel regression, preserving output logs."""
from pathlib import Path
import queue
import os
import json
import socket
from run_network_player_motion_dual_check import persistent_snapshot
import subprocess
import threading
import time

ROOT = Path(__file__).resolve().parents[1]
GODOT = Path(os.environ.get('GODOT_BIN', 'D:/Godot_v4.6.3-stable_win64.exe/Godot_v4.6.3-stable_win64_console.exe'))
LOGS = ROOT / '.workbuddy' / 'tmp'
BASE = [str(GODOT), '--headless', '--verbose', '--path', str(ROOT), 'res://tools/combat_inventory_dual_check.tscn', '--']


def main():
    if not LOGS.is_dir():
        raise NotADirectoryError(LOGS)
    before = persistent_snapshot()
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    processes, threads, outputs = {}, {}, {'host': [], 'client': []}
    events = queue.Queue()

    def start(role):
        process = subprocess.Popen(BASE + ['--role=' + role, '--port=' + str(port)], cwd=ROOT,
                                   stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                   encoding='utf-8', errors='replace')
        processes[role] = process

        def collect():
            for line in process.stdout:
                outputs[role].append(line)
                events.put((role, line))
            events.put((role, None))

        threads[role] = threading.Thread(target=collect, daemon=True)
        threads[role].start()

    result = 1
    try:
        start('host')
        deadline = time.monotonic() + 90
        completed = set()
        while len(completed) < 2:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError('Oil/credits dual check exceeded 90 seconds')
            role, line = events.get(timeout=remaining)
            if line is None:
                completed.add(role)
                if role == 'host' and 'client' not in processes:
                    raise RuntimeError('Host exited before readiness')
                continue
            print(role + ': ' + line.rstrip(), flush=True)
            if role == 'host' and 'COMBAT_DUAL_HOST_READY' in line and 'client' not in processes:
                start('client')
        for thread in threads.values():
            thread.join(timeout=2)
        for process in processes.values():
            process.wait(timeout=5)
        markers = {'host': ['COMBAT_DUAL_COMPLETE role=host checks=16 failures=0'],
                   'client': ['COMBAT_DUAL_COMPLETE role=client checks=17 failures=0']}
        for role, required in markers.items():
            text = ''.join(outputs[role])
            if processes[role].returncode != 0 or any(marker not in text for marker in required):
                raise RuntimeError(role + ' exit/marker validation failed')
            if any(bad in text for bad in ['SCRIPT ERROR:', 'COMBAT_DUAL_FAILED', 'Parse Error:', 'ERROR:', 'COMBAT_DUAL FAIL', 'ObjectDB instances leaked']):
                raise RuntimeError(role + ' error log is not clean')
        result = 0
    finally:
        for process in processes.values():
            if process.poll() is None:
                process.terminate()
        for process in processes.values():
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait(timeout=5)
        for thread in threads.values():
            thread.join(timeout=2)
        after = persistent_snapshot()
        (LOGS / "combat_inventory_dual_report.json").write_text(json.dumps({"persistent_unchanged": before == after, "host_exit": processes["host"].returncode if "host" in processes else None, "client_exit": processes.get("client").returncode if "client" in processes else None}, indent=2), encoding="utf-8")
        for role, lines in outputs.items():
            (LOGS / ('combat_inventory_dual_' + role + '.log')).write_text(''.join(lines), encoding='utf-8')
        if before != after:
            raise RuntimeError("Persistent config/achievement/save files changed; preserved user files")
    if result == 0:
        print('COMBAT_DUAL_RESULT PASS host_and_client=true persistence=unchanged')
    return result


if __name__ == '__main__':
    raise SystemExit(main())
