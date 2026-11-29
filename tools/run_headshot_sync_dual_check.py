"""Run real ENet headshot presentation regression; only terminate owned processes."""
import argparse
import json
import re
import socket
import subprocess
import time
from pathlib import Path
from run_network_player_motion_dual_check import GODOT, ROOT, persistent_snapshot


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--log-dir', type=Path)
    args = parser.parse_args()
    logs = args.log_dir or ROOT / '.workbuddy' / 'tmp' / time.strftime('headshot_sync_%Y%m%d_%H%M%S')
    logs.mkdir(parents=True, exist_ok=True)
    before = persistent_snapshot()
    (logs / 'persistent_before.json').write_text(json.dumps(before, indent=2), encoding='utf-8')
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.bind(('127.0.0.1', 0))
        port = sock.getsockname()[1]
    processes, handles = {}, {}
    result = 1
    try:
        for role in ('host', 'client'):
            if role == 'client':
                deadline = time.monotonic() + 35
                while 'HEADSHOT_SYNC_HOST_READY' not in (logs / 'host.log').read_text(encoding='utf-8', errors='replace'):
                    if processes['host'].poll() is not None or time.monotonic() > deadline:
                        raise RuntimeError('Host did not become ready; inspect host.log')
                    time.sleep(.1)
            handles[role] = (logs / (role + '.log')).open('w', encoding='utf-8')
            command = [str(GODOT), '--headless', '--verbose', '--path', str(ROOT),
                       'res://tools/headshot_sync_dual_check.tscn', '--', '--role=' + role, '--port=' + str(port)]
            processes[role] = subprocess.Popen(command, cwd=ROOT, stdout=handles[role], stderr=subprocess.STDOUT)
        deadline = time.monotonic() + 60
        while any(p.poll() is None for p in processes.values()):
            if time.monotonic() > deadline:
                raise TimeoutError('Headshot dual check exceeded 60 seconds')
            time.sleep(.1)
        for role, process in processes.items():
            text = (logs / (role + '.log')).read_text(encoding='utf-8', errors='replace')
            markers = re.findall(r'HEADSHOT_SYNC_' + role.upper() + r'_COMPLETE checks=\d+ failures=0', text)
            bad = re.findall(r'^.*(?:SCRIPT ERROR:|ERROR:|WARNING:|HEADSHOT_SYNC_FAILED).*$', text, re.MULTILINE)
            print(role, 'exit=', process.returncode, 'markers=', markers, 'diagnostics=', bad)
            if process.returncode != 0 or not markers or bad:
                raise RuntimeError(role + ' regression failed; inspect logs')
        result = 0
    finally:
        for process in processes.values():
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=5)
        for handle in handles.values():
            handle.close()
        after = persistent_snapshot()
        (logs / 'persistent_after.json').write_text(json.dumps(after, indent=2), encoding='utf-8')
        if before != after:
            raise RuntimeError('Persistent player data changed; inspect snapshots before continuing')
        print('Persistent data unchanged; logs:', logs)
    print('HEADSHOT_SYNC_RESULT', 'PASS' if result == 0 else 'FAIL')
    return result


if __name__ == '__main__':
    raise SystemExit(main())
