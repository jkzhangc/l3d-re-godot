"""主代理串行启动真实 ENet 医疗箱双端验证；仅清理本次持有的 PID。"""
from pathlib import Path
import hashlib
import os
import re
import socket
import subprocess
import sys
import threading
import time

ROOT = Path(__file__).resolve().parents[1]
GODOT = Path(os.environ.get(
    'GODOT_BIN',
    'D:/Godot_v4.6.3-stable_win64.exe/Godot_v4.6.3-stable_win64_console.exe',
))
BAD = re.compile(r'\b(?:SCRIPT ERROR|ERROR)\b|AID_BOX_DUAL_FAILED|AID_BOX_DUAL_CHECK FAIL')
TIMEOUT = 90.0


def persistent_snapshot():
    """早于 Godot 启动取哈希，覆盖 autoload 启动前后的真实持久化文件。"""
    project = (ROOT / 'project.godot').read_text(encoding='utf-8')
    name_match = re.search(r'^config/name="([^"]+)"', project, re.MULTILINE)
    if not name_match:
        raise RuntimeError('无法解析应用名称，拒绝跳过真实用户目录哈希')
    if re.search(r'^config/use_custom_user_dir=true', project, re.MULTILINE):
        raise RuntimeError('自定义 user:// 路径需要明确适配；拒绝猜测持久化位置')
    app_name = name_match.group(1)
    if sys.platform == 'win32':
        base = Path(os.environ['APPDATA']) / 'Godot' / 'app_userdata'
    elif sys.platform == 'darwin':
        base = Path.home() / 'Library' / 'Application Support' / 'Godot' / 'app_userdata'
    else:
        base = Path(os.environ.get('XDG_DATA_HOME', str(Path.home() / '.local' / 'share')))
        base = base / 'godot' / 'app_userdata'
    user = base / app_name
    targets = [ROOT / 'config.json', user / 'config.json', user / 'achievements.json']
    saves = user / 'saves'
    result = {'saves_directory_exists': saves.is_dir()}
    if saves.is_dir():
        targets.extend(sorted(path for path in saves.rglob('*') if path.is_file()))
    for path in targets:
        result[str(path)] = hashlib.sha256(path.read_bytes()).hexdigest() if path.is_file() else None
    return result


def main():
    log_dir = ROOT / '.workbuddy' / 'tmp'
    if not log_dir.is_dir():
        raise RuntimeError(f'既有测试日志目录不存在：{log_dir}')
    if not GODOT.is_file():
        raise RuntimeError(f'请设置 GODOT_BIN：{GODOT}')
    before = persistent_snapshot()
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
        probe.bind(('127.0.0.1', 0))
        port = probe.getsockname()[1]
    processes = {}
    readers = []
    outputs = {'host': [], 'client': []}
    events = {key: threading.Event() for key in ('ready', 'failed', 'changed')}
    logs = {}
    deadline = time.monotonic() + TIMEOUT
    passed = False

    def capture(role, proc):
        try:
            for line in proc.stdout:
                outputs[role].append(line)
                logs[role].write(line)
                logs[role].flush()
                if role == 'host' and 'AID_BOX_DUAL_HOST_READY' in line:
                    events['ready'].set()
                if BAD.search(line):
                    events['failed'].set()
                events['changed'].set()
        except (OSError, ValueError) as exc:
            outputs[role].append(f'AID_BOX_DUAL_FAILED 日志读取失败：{exc}\n')
            events['failed'].set()
        finally:
            proc.stdout.close()
            events['changed'].set()

    def start(role):
        logs[role] = (log_dir / f'aid_box_dual_{role}.log').open('w', encoding='utf-8')
        # 引擎自己的日志同样定向到既有 tmp；不使用 --net-test，避免生产自动开局分支。
        args = [str(GODOT), '--headless', '--path', str(ROOT),
                '--log-file', str(log_dir / f'aid_box_dual_{role}_engine.log'),
                'res://tools/aid_box_dual_check.tscn', '--',
                f'--role={role}', f'--port={port}']
        proc = subprocess.Popen(
            args, cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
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
            raise TimeoutError('双端验证超过总 deadline')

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
        required = all(
            f'AID_BOX_DUAL_CASE_COMPLETE role={role} case={case}' in ''.join(outputs[role])
            for role in outputs for case in range(5)
        )
        required = required and all(
            f'AID_BOX_DUAL_WORLD_REPAIRED case={case}' in client_output for case in range(4)
        )
        required = required and all(
            f'AID_BOX_DUAL_FEEDBACK_RECEIVED case={case}' in client_output for case in (0, 3, 4)
        )
        passed = (
            host.returncode == client.returncode == 0
            and 'AID_BOX_DUAL_HOST_COMPLETE' in host_output
            and 'AID_BOX_DUAL_CLIENT_COMPLETE' in client_output
            and required
            and not BAD.search(host_output + client_output)
            and not any(reader.is_alive() for reader in readers)
        )
    except (OSError, RuntimeError, TimeoutError) as exc:
        print(f'AID_BOX_DUAL_RUNNER_FAILED {exc}', flush=True)
    finally:
        # 只操作此 runner 创建并持有的 Popen；无进程名匹配或全局 taskkill。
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
        if any(reader.is_alive() for reader in readers):
            passed = False
        for handle in logs.values():
            handle.close()
        try:
            unchanged = persistent_snapshot() == before
        except OSError as exc:
            unchanged = False
            print(f'AID_BOX_DUAL_RUNNER_FAILED 持久化核查失败：{exc}', flush=True)
        if not unchanged:
            passed = False
            print('AID_BOX_DUAL_RUNNER_FAILED 真实 config/存档/成就发生变化；不会擅自回滚', flush=True)
        print('HOST\n' + ''.join(outputs['host']) + '\nCLIENT\n' + ''.join(outputs['client']))
        print('AID_BOX_DUAL_PERSISTENCE ' + ('PASS' if unchanged else 'FAIL'), flush=True)
        print('AID_BOX_DUAL_RESULT ' + ('PASS' if passed else 'FAIL'), flush=True)
    return 0 if passed else 1


if __name__ == '__main__':
    raise SystemExit(main())
