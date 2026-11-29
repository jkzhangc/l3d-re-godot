"""Run two real ENet peers against production alarm RPC and consumed-prop sync."""
from pathlib import Path
import os
import socket
import subprocess
import threading

ROOT = Path(__file__).resolve().parents[1]
GODOT = Path(os.environ.get('GODOT_BIN', 'D:/Godot_v4.6.3-stable_win64.exe/Godot_v4.6.3-stable_win64_console.exe'))
BASE = [str(GODOT), '--headless', '--path', str(ROOT), 'res://tools/alarm_audio_dual_check.tscn', '--']


def main():
    log_dir = ROOT / '.workbuddy' / 'tmp'
    assert log_dir.is_dir(), log_dir
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
        probe.bind(('127.0.0.1', 0))
        port = probe.getsockname()[1]
    ready = threading.Event()
    host_lines = []
    host = subprocess.Popen(BASE + ['--role=host', f'--port={port}'], cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding='utf-8', errors='replace')

    def read_host():
        for line in host.stdout:
            host_lines.append(line)
            if 'ALARM_DUAL_HOST_READY' in line:
                ready.set()

    reader = threading.Thread(target=read_host, daemon=True)
    reader.start()
    client = None
    client_output = ''
    try:
        if not ready.wait(30):
            raise RuntimeError('Host did not become ready')
        client = subprocess.Popen(BASE + ['--role=client', f'--port={port}'], cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding='utf-8', errors='replace')
        client_output, _ = client.communicate(timeout=45)
        host.wait(timeout=15)
        reader.join(timeout=5)
        host_output = ''.join(host_lines)
        bad = ['SCRIPT ERROR', 'ERROR:', 'ALARM_DUAL_FAILED']
        passed = host.returncode == client.returncode == 0 and 'ALARM_DUAL_HOST_COMPLETE' in host_output and 'ALARM_DUAL_CLIENT_COMPLETE' in client_output and not any(s in host_output + client_output for s in bad)
        print('HOST\n' + host_output + '\nCLIENT\n' + client_output)
        print('ALARM_AUDIO_DUAL_RESULT ' + ('PASS' if passed else 'FAIL'))
        return 0 if passed else 1
    finally:
        for proc in [client, host]:
            if proc is not None and proc.poll() is None:
                proc.terminate()
                proc.wait(timeout=10)
        reader.join(timeout=5)
        (log_dir / 'alarm_audio_dual_host.log').write_text(''.join(host_lines), encoding='utf-8')
        (log_dir / 'alarm_audio_dual_client.log').write_text(client_output, encoding='utf-8')


if __name__ == '__main__':
    raise SystemExit(main())
