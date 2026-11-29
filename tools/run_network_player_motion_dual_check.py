"""主代理串行运行：真实 ENet Host + GPU Client；仅清理本 runner 持有的 Popen。"""
from pathlib import Path
import argparse
import hashlib
import json
import os
import re
import socket
import subprocess
import sys
import threading
import time
from network_motion_latency import analyze

ROOT = Path(__file__).resolve().parents[1]
GODOT = Path(os.environ.get(
    'GODOT_BIN',
    'D:/Godot_v4.6.3-stable_win64.exe/Godot_v4.6.3-stable_win64_console.exe',
))
PREFIX = 'NETWORK_PLAYER_MOTION_DUAL'
BAD = re.compile(r'\b(?:SCRIPT ERROR|ERROR)\b|NETWORK_PLAYER_MOTION_DUAL_(?:FAILED|CHECK FAIL)')
TIMEOUT = 90.0


def persistent_snapshot():
    """在 autoload 启动前取真实持久化哈希，结束后核对新增/删除文件。"""
    project = (ROOT / 'project.godot').read_text(encoding='utf-8')
    match = re.search(r'^config/name="([^"]+)"', project, re.MULTILINE)
    if not match:
        raise RuntimeError('无法解析应用名称，拒绝跳过真实用户目录哈希')
    if re.search(r'^config/use_custom_user_dir=true', project, re.MULTILINE):
        raise RuntimeError('自定义 user:// 路径需要明确适配，不猜测持久化位置')
    if sys.platform == 'win32':
        base = Path(os.environ['APPDATA']) / 'Godot' / 'app_userdata'
    elif sys.platform == 'darwin':
        base = Path.home() / 'Library' / 'Application Support' / 'Godot' / 'app_userdata'
    else:
        base = Path(os.environ.get('XDG_DATA_HOME', str(Path.home() / '.local' / 'share')))
        base = base / 'godot' / 'app_userdata'
    user = base / match.group(1)
    targets = [ROOT / 'config.json', user / 'config.json', user / 'achievements.json']
    saves = user / 'saves'
    result = {'saves_directory_exists': saves.is_dir()}
    if saves.is_dir():
        targets.extend(sorted(path for path in saves.rglob('*') if path.is_file()))
    for path in targets:
        result[str(path)] = hashlib.sha256(path.read_bytes()).hexdigest() if path.is_file() else None
    return result


def validate_output(role, text):
    """完成标记必须唯一，宣称的断言数必须与实际 PASS 日志条数相同。"""
    if BAD.search(text):
        raise RuntimeError(f'{role} 日志存在脚本/引擎错误或失败断言')
    checks = re.findall(
        rf'^{PREFIX}_CHECK PASS role={role} case=-?\d+ .+$', text, re.MULTILINE,
    )
    complete = re.findall(rf'^{PREFIX}_{role.upper()}_COMPLETE checks=(\d+)$', text, re.MULTILINE)
    clean = re.findall(rf'^{PREFIX}_CLEAN_EXIT role={role} checks=(\d+)$', text, re.MULTILINE)
    minimum = 12 if role == 'host' else 55
    if len(complete) != 1 or len(clean) != 1:
        raise RuntimeError(f'{role} 缺少唯一业务完成/清理结束标记')
    if int(clean[0]) != len(checks) or int(complete[0]) < minimum or int(clean[0]) < int(complete[0]):
        raise RuntimeError(f'{role} 实际断言数/完成计数不符：PASS={len(checks)}, complete={complete}, clean={clean}')
    for case in range(2):
        marker = f'{PREFIX}_CASE_COMPLETE role={role} case={case}'
        if text.splitlines().count(marker) != 1:
            raise RuntimeError(f'{role} 缺少唯一运动用例完成标记 case={case}')
    if role == 'client':
        for stage in range(2):
            if text.splitlines().count(f'{PREFIX}_LIFECYCLE stage={stage}') != 1:
                raise RuntimeError(f'Client 缺少生死阶段验收 stage={stage}')
        for kind in ('WORLD', 'SCREEN', 'ARRIVAL'):
            records = [json.loads(payload) for payload in re.findall(
                rf'^{PREFIX}_{kind} (.+)$', text, re.MULTILINE,
            )]
            if [row.get('case') for row in records] != [0, 1]:
                raise RuntimeError(f'Client 缺少两档独立 {kind} 统计')
            if kind == 'WORLD' and any(row['seconds'] < 2.0 or row['samples'] < 80 for row in records):
                raise RuntimeError('Client 有效连续世界轨迹不足')
            if kind == 'ARRIVAL' and any(row['accepted_hot'] < 60 or row['gap_ms'].get('count', 0) < 59 for row in records):
                raise RuntimeError('Client 实际到包统计不足')


def validate_trace(path):
    """轨迹必须来自真实 process/GPU 帧；不以平均帧率或均匀分布作绝对网络保证。"""
    groups = {0: [], 1: []}
    with path.open(encoding='utf-8') as handle:
        for line in handle:
            row = json.loads(line)
            if row.get('case') not in groups:
                raise RuntimeError('轨迹含未知用例')
            groups[row['case']].append(row)
    for case, rows in groups.items():
        if len(rows) < 80 or rows[-1]['us'] - rows[0]['us'] < 2_000_000:
            raise RuntimeError(f'轨迹日志未覆盖至少 2 秒有效连续运动 case={case}')
        if any(b['us'] <= a['us'] or b['frame'] <= a['frame'] for a, b in zip(rows, rows[1:])):
            raise RuntimeError(f'真实帧序列时间或帧号不前进 case={case}')
        if any(b['world_x'] - a['world_x'] < -0.25 for a, b in zip(rows, rows[1:])):
            raise RuntimeError(f'世界坐标出现大的反向跳跃 case={case}')


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--timeout', type=float, default=TIMEOUT, help='两进程共用总 deadline 秒数')
    parser.add_argument('--tunnel', action='store_true', help='only own temporary cloud tunnel; no public lobby room')
    parser.add_argument('--fps', type=int, default=120, choices=[30, 60, 120])
    parser.add_argument('--variant', choices=['base', 'late', 'threaded'], default='base')
    parser.add_argument('--legacy-delay', action='store_true', help='fixture-only pre-fix additive jitter policy A/B')
    parser.add_argument('--shadow-delay', action='store_true', help='observe pre-fix buffer on identical packets without writing its position')
    options = parser.parse_args(argv)
    if options.timeout <= 0.0:
        parser.error('--timeout 必须大于 0')
    log_dir = ROOT / '.workbuddy' / 'tmp'
    if not log_dir.is_dir():
        raise RuntimeError(f'既有日志目录不存在：{log_dir}')
    if not GODOT.is_file():
        raise RuntimeError(f'请设置 GODOT_BIN：{GODOT}')
    before = persistent_snapshot()
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
        probe.bind(('127.0.0.1', 0))
        port = probe.getsockname()[1]
    tag = f'network_player_motion_dual_{os.getpid()}_{time.time_ns()}'
    processes = {}
    readers = []
    outputs = {'host': [], 'client': []}
    logs = {}
    engine_paths = {}
    events = {key: threading.Event() for key in ('ready', 'failed', 'changed')}
    deadline = time.monotonic() + options.timeout
    passed = False
    endpoint = {}
    report = {'fps': options.fps, 'variant': options.variant, 'cloud': options.tunnel, 'legacy_delay': options.legacy_delay, 'shadow_delay': options.shadow_delay}
    print(f'{PREFIX}_LOG_PREFIX {log_dir / tag}', flush=True)

    def capture(role, proc):
        try:
            for line in proc.stdout:
                outputs[role].append(line)
                logs[role].write(line)
                logs[role].flush()
                if role == 'host' and line.startswith(f'{PREFIX}_ENDPOINT '):
                    endpoint.update(json.loads(line.split(' ', 1)[1]))
                if role == 'host' and line.strip() == f'{PREFIX}_HOST_READY':
                    events['ready'].set()
                if BAD.search(line):
                    events['failed'].set()
                events['changed'].set()
        except (OSError, ValueError) as exc:
            outputs[role].append(f'{PREFIX}_FAILED 日志读取失败：{exc}\n')
            events['failed'].set()
        finally:
            proc.stdout.close()
            events['changed'].set()

    def start(role):
        logs[role] = (log_dir / f'{tag}_{role}.log').open('w', encoding='utf-8')
        engine_paths[role] = log_dir / f'{tag}_{role}_engine.log'
        # Host 先 headless 就绪，再启动真实 GPU Client；不传 --net-test、--fixed-fps。
        args = [str(GODOT), '--path', str(ROOT), '--log-file', str(engine_paths[role])]
        if role == 'host':
            args.append('--headless')
        args.extend(['res://tools/network_player_motion_dual_check.tscn', '--',
                     f'--role={role}', f'--port={port if role == "host" else endpoint["port"]}',
                     f'--log-prefix={tag}', f'--motion-fps={options.fps}'])
        if options.tunnel and role == 'host':
            args.append('--motion-tunnel')
        if role == 'client':
            args.append(f'--motion-address={endpoint["address"]}')
        if options.shadow_delay:
            args.append('--motion-shadow-delay')
        if options.legacy_delay:
            args.append('--motion-legacy-delay')
        if options.variant == 'late':
            args.append('--net-phase-late-render-poll')
        elif options.variant == 'threaded':
            args.append('--net-tunnel-threaded-io')
        proc = subprocess.Popen(args, cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                text=True, encoding='utf-8', errors='replace')
        processes[role] = proc
        reader = threading.Thread(target=capture, args=(role, proc), daemon=True)
        readers.append(reader)
        reader.start()
        return proc

    def check_deadline():
        if events['failed'].is_set():
            raise RuntimeError('双端日志出现脚本/引擎错误或失败断言')
        if time.monotonic() >= deadline:
            raise TimeoutError('双端验证超过共用总 deadline')

    try:
        host = start('host')
        while not events['ready'].is_set():
            check_deadline()
            if host.poll() is not None:
                raise RuntimeError(f'Host 在就绪前退出：{host.returncode}')
            events['changed'].wait(0.1)
            events['changed'].clear()
        check_deadline()
        if not endpoint or not 0 < int(endpoint.get('port', 0)) < 65536:
            raise RuntimeError('Host ready without valid endpoint')
        if not options.tunnel and endpoint.get('address') != '127.0.0.1':
            raise RuntimeError('unexpected LAN endpoint')
        client = start('client')
        while host.poll() is None or client.poll() is None:
            check_deadline()
            if any(proc.poll() not in (None, 0) for proc in processes.values()):
                raise RuntimeError('双端进程异常退出')
            events['changed'].wait(0.1)
            events['changed'].clear()
        for reader in readers:
            reader.join(timeout=min(5.0, max(0.0, deadline - time.monotonic())))
        check_deadline()
        if host.returncode != 0 or client.returncode != 0 or any(reader.is_alive() for reader in readers):
            raise RuntimeError('双端未正常退出或日志读取未结束')
        for role in outputs:
            text = ''.join(outputs[role])
            validate_output(role, text)
            if not engine_paths[role].is_file():
                raise RuntimeError(f'{role} 缺少引擎日志')
            if BAD.search(engine_paths[role].read_text(encoding='utf-8-sig', errors='replace')):
                raise RuntimeError(f'{role} 引擎文件日志出现错误')
        validate_trace(log_dir / f'{tag}_trace.jsonl')
        def load_trace(suffix):
            return [json.loads(line) for line in (log_dir / f'{tag}_{suffix}.jsonl').read_text(encoding='utf-8').splitlines()]
        host_rows, client_rows, arrival_rows = load_trace('host_trace'), load_trace('trace'), load_trace('arrival_trace')
        report['motion_latency'] = analyze(host_rows, client_rows, arrival_rows)
        if options.shadow_delay:
            shadow_rows = [dict(row, world_x=row['legacy_world_x'], delay_ms=row['legacy_delay_ms']) for row in client_rows]
            report['legacy_shadow_latency'] = analyze(host_rows, shadow_rows, arrival_rows)
        passed = True
    except (OSError, RuntimeError, TimeoutError, ValueError, KeyError) as exc:
        report['error'] = str(exc)
        print(f'{PREFIX}_RUNNER_FAILED {exc}', flush=True)
    finally:
        # 只操作本 runner 创建并持有的 Popen；绝无按名称杀进程、taskkill 或清理其他会话。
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
        except (OSError, RuntimeError, KeyError) as exc:
            unchanged = False
            print(f'{PREFIX}_RUNNER_FAILED 持久化核查失败：{exc}', flush=True)
        if not unchanged:
            passed = False
            print(f'{PREFIX}_RUNNER_FAILED config/存档/成就变化；不会擅自回滚', flush=True)
        print('HOST\n' + ''.join(outputs['host']) + '\nCLIENT\n' + ''.join(outputs['client']))
        report.update({'ok': passed, 'persistence_preserved': unchanged, 'log_prefix': str(log_dir / tag)})
        (log_dir / f'{tag}_summary.json').write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding='utf-8')
        print(f'{PREFIX}_PERSISTENCE ' + ('PASS' if unchanged else 'FAIL'), flush=True)
        print(f'{PREFIX}_RESULT ' + ('PASS' if passed else 'FAIL'), flush=True)
    return 0 if passed else 1


if __name__ == '__main__':
    raise SystemExit(main())
