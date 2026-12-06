#!/usr/bin/env python3
"""Serial real-Godot player pose regressions; never changes production save/config files."""
import argparse
import os
from pathlib import Path
import re
import subprocess
import sys
import time

from run_network_player_motion_dual_check import persistent_snapshot

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_GODOT = "D:/Godot_v4.6.3-stable_win64.exe/Godot_v4.6.3-stable_win64_console.exe"
BAD = re.compile(r"SCRIPT ERROR|(?:^|\n)ERROR:|POSE_PROBE FAIL|PLAYER_POSE_RECOVERY FAIL")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("checks", nargs="*", choices=["input", "recovery"])
    parser.add_argument("--godot", default=os.environ.get("GODOT_BIN", DEFAULT_GODOT))
    parser.add_argument("--rendered", action="store_true", help="Use real desktop renderer, not phone hardware")
    args = parser.parse_args()
    before = persistent_snapshot()
    logdir = ROOT / ".workbuddy" / "tmp"
    logdir.mkdir(parents=True, exist_ok=True)
    failed = False
    try:
        for check in args.checks or ["input", "recovery"]:
            log = logdir / f"player_pose_{check}_{time.time_ns()}.log"
            cmd = [args.godot, "--path", str(ROOT)]
            cmd += ["--rendering-method", "gl_compatibility"] if args.rendered else ["--headless"]
            cmd += [f"res://tools/player_pose_{check}_check.tscn"]
            print(f"POSE_RUN start {check}; log={log}", flush=True)
            with log.open("wb") as out:
                result = subprocess.run(cmd, cwd=ROOT, stdout=out, stderr=subprocess.STDOUT, timeout=240)
            text = log.read_text(encoding="utf-8", errors="replace")
            complete = "POSE_PROBE COMPLETE failures=0" if check == "input" else "PLAYER_POSE_RECOVERY COMPLETE checks="
            ok = result.returncode == 0 and complete in text and "failures=0" in text and not BAD.search(text)
            failed |= not ok
            for line in text.splitlines():
                if "COMPLETE" in line or "FAIL" in line or "ERROR" in line:
                    print(line)
            print(f"POSE_RUN {'PASS' if ok else 'FAIL'} {check} exit={result.returncode}", flush=True)
    finally:
        unchanged = before == persistent_snapshot()
        failed |= not unchanged
        print(f"POSE_RUN persistence_unchanged={unchanged}", flush=True)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
