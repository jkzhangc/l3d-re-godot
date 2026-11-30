"""Serial headless regression with real touch events and persistence protection."""
from pathlib import Path
import argparse
import json
import os
import re
import subprocess
from run_network_player_motion_dual_check import persistent_snapshot

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_GODOT = os.environ.get(
    "GODOT_BIN",
    "D:/Godot_v4.6.3-stable_win64.exe/Godot_v4.6.3-stable_win64_console.exe",
)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", default=DEFAULT_GODOT)
    args = parser.parse_args()
    before = persistent_snapshot()
    command = [args.godot, "--headless", "--path", str(ROOT), "--quit-after", "2400",
               "res://tools/touch_ui_navigation_check.tscn"]
    result = subprocess.run(command, cwd=ROOT, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, encoding="utf-8", errors="replace", timeout=90)
    after = persistent_snapshot()
    output_dir = ROOT / ".workbuddy/tmp"
    output_dir.mkdir(parents=True, exist_ok=True)
    (output_dir / "touch_ui_navigation.log").write_text(result.stdout, encoding="utf-8")
    report = {"command": command, "returncode": result.returncode,
              "persistent_unchanged": before == after, "before": before, "after": after}
    (output_dir / "touch_ui_navigation_report.json").write_text(
        json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
    markers = re.findall(r"^TOUCH_UI_COMPLETE checks=(\d+) failures=(\d+)$", result.stdout, re.M)
    passed = re.findall(r"^TOUCH_UI PASS .+$", result.stdout, re.M)
    if (result.returncode != 0 or re.search(r"SCRIPT ERROR|^ERROR:|TOUCH_UI FAIL", result.stdout, re.M)
            or len(markers) != 1 or markers[0] != (str(len(passed)), "0") or len(passed) < 100):
        raise SystemExit("Touch UI regression FAILED; see .workbuddy/tmp/touch_ui_navigation.log")
    if before != after:
        raise SystemExit("Persistence changed; preserved files as-is, see report (never blindly restore user edits)")
    print(f"TOUCH_UI_RUNNER PASS checks={len(passed)} persistence=unchanged")


if __name__ == "__main__":
    main()
