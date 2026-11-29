"""由主代理串行运行真实 ENet 双端测试；只清理本次创建的 PID。"""
from pathlib import Path
import os
import re
import socket
import subprocess
import threading
import time

ROOT = Path(__file__).resolve().parents[1]
GODOT = Path(os.environ.get(
    'GODOT_BIN',
    'D:/Godot_v4.6.3-stable_win64.exe/Godot_v4.6.3-stable_win64_console.exe',
))
BASE = [str(GODOT), '--headless', '--path', str(ROOT),
        'res://tools/door_space_dual_check.tscn', '--']
BAD = re.compile(r'SCRIPT ERROR|ERROR:|DOOR_SPACE_DUAL_FAILED|DOOR_SPACE_DUAL_CHECK FAIL')
TIMEOUT = 90.0


def main():
    log_dir = ROOT / '.workbuddy' / 'tmp'
    if not log_dir.is_dir():
        raise RuntimeError(f'测试日志目录不存在：{log_dir}')
    if not GODOT.is_file():
        raise RuntimeError(f'请设置 GODOT_BIN：{GODOT}')
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
        probe.bind(('127.0.0.1', 0))
        port = probe.getsockname()[1]
    processes = {}
    readers = []
    outputs = {'host': [], 'client': []}
    events = {key: threading.Event() for key in ('ready', 'failed', 'changed')}
    logs = {role: (log_dir / f'door_space_dual_{role}.log').open('w', encoding='utf-8')
            for role in outputs}
    deadline = time.monotonic() + TIMEOUT
    passed = False

    def capture(role, proc):
        try:
            for line in proc.stdout:
                outputs[role].append(line)
                logs[role].write(line)
                logs[role].flush()
                if role == 'host' and 'DOOR_SPACE_DUAL_HOST_READY' in line:
                    events['ready'].set()
                if BAD.search(line):
                    events['failed'].set()
                events['changed'].set()
        finally:
            proc.stdout.close()
            events['changed'].set()

    def start(role):
        proc = subprocess.Popen(
            BASE + [f'--role={role}', f'--port={port}'], cwd=ROOT,
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            text=True, encoding='utf-8', errors='replace',
        )
        processes[role] = proc
        reader = threading.Thread(target=capture, args=(role, proc), daemon=True)
        readers.append(reader)
        reader.start()
        return proc

    def check_deadline():
        if events['failed'].is_set():
            raise RuntimeError('双端日志出现脚本或引擎错误')
        if time.monotonic() >= deadline:
            raise TimeoutError('双端测试超过总 deadline')

    try:
        host = start('host')
        while not events['ready'].is_set():
            check_deadline()
            if host.poll() is not None:
                raise RuntimeError(f'Host 在就绪前退出：{host.returncode}')
            events['changed'].wait(0.1)
            events['changed'].clear()
        client = start('client')
        while host.poll() is None or client.poll() is None:
            check_deadline()
            if any(proc.poll() not in (None, 0) for proc in processes.values()):
                raise RuntimeError('双端进程异常退出')
            events['changed'].wait(0.1)
            events['changed'].clear()
        for reader in readers:
            reader.join(timeout=5)
        host_output = ''.join(outputs['host'])
        client_output = ''.join(outputs['client'])
        passed = (
            host.returncode == client.returncode == 0
            and 'DOOR_SPACE_DUAL_HOST_COMPLETE' in host_output
            and 'DOOR_SPACE_DUAL_CLIENT_COMPLETE' in client_output
            and not BAD.search(host_output + client_output)
            and not any(reader.is_alive() for reader in readers)
        )
    except (OSError, RuntimeError, TimeoutError) as exc:
        print(f'DOOR_SPACE_DUAL_RUNNER_FAILED {exc}', flush=True)
    finally:
        # 只操作此 runner 持有的 Popen；不使用进程名或全局 taskkill。
        for proc in processes.values():
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait(timeout=5)
        for reader in readers:
            reader.join(timeout=5)
        for handle in logs.values():
            handle.close()
        print('HOST\n' + ''.join(outputs['host']) + '\nCLIENT\n' + ''.join(outputs['client']))
        print('DOOR_SPACE_DUAL_RESULT ' + ('PASS' if passed else 'FAIL'), flush=True)
    return 0 if passed else 1


if __name__ == '__main__':
    raise SystemExit(main())
