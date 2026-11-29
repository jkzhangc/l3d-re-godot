#!/usr/bin/env python3
"""Run isolated real-ENet Host/Client finale regression, preserving output logs."""
from pathlib import Path
import queue
import subprocess
import threading
import time

ROOT = Path(__file__).resolve().parents[1]
GODOT = Path('D:/Godot_v4.6.3-stable_win64.exe/Godot_v4.6.3-stable_win64_console.exe')
LOGS = ROOT / '.workbuddy' / 'tmp'
BASE = [str(GODOT), '--headless', '--verbose', '--path', str(ROOT), 'res://tools/finale_dual_check.tscn', '--']


def main():
    if not LOGS.is_dir():
        raise NotADirectoryError(LOGS)
    processes, threads, outputs = {}, {}, {'host': [], 'client': []}
    events = queue.Queue()

    def start(role):
        process = subprocess.Popen(BASE + ['--role=' + role, '--port=28347'], cwd=ROOT,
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
                raise TimeoutError('Finale dual check exceeded 90 seconds')
            role, line = events.get(timeout=remaining)
            if line is None:
                completed.add(role)
                if role == 'host' and 'client' not in processes:
                    raise RuntimeError('Host exited before readiness')
                continue
            print(role + ': ' + line.rstrip(), flush=True)
            if role == 'host' and 'FINALE_DUAL_HOST_READY' in line and 'client' not in processes:
                start('client')
        for thread in threads.values():
            thread.join(timeout=2)
        for process in processes.values():
            process.wait(timeout=5)
        markers = {'host': ['FINALE_DUAL_HOST_FUEL_FULL', 'FINALE_DUAL_HOST_ED', 'FINALE_DUAL_HOST_COMPLETE', 'FINALE_DUAL_HOST_ENEMIES_FROZEN', 'FINALE_DUAL_HOST_FREEZE_CLEAN'],
                   'client': ['FINALE_DUAL_CLIENT_REJECTED_EMPTY_FUEL', 'FINALE_DUAL_CLIENT_REQUEST_FULL_FUEL',
                              'FINALE_DUAL_CLIENT_ED', 'FINALE_DUAL_CLIENT_COMPLETE', 'FINALE_DUAL_CLIENT_ENEMIES_FROZEN', 'FINALE_DUAL_CLIENT_FREEZE_CLEAN']}
        for role, required in markers.items():
            text = ''.join(outputs[role])
            if processes[role].returncode != 0 or any(marker not in text for marker in required):
                raise RuntimeError(role + ' exit/marker validation failed')
            if any(bad in text for bad in ['SCRIPT ERROR:', 'FINALE_DUAL_FAILED', 'Parse Error:', 'ERROR:']):
                raise RuntimeError(role + ' error log is not clean')
        result = 0
        print('FINALE_DUAL_RESULT PASS host_and_client=true')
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
        for role, lines in outputs.items():
            (LOGS / ('finale_dual_' + role + '.log')).write_text(''.join(lines), encoding='utf-8')
    return result


if __name__ == '__main__':
    raise SystemExit(main())
