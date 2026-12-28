#!/usr/bin/env python3
"""Static gate for the shared Creative Workshop UI integration."""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
FILES = [
    ROOT / "script/creator/studio.gd",
    ROOT / "script/creator/map_editor.gd",
    ROOT / "script/creator/campaign_editor.gd",
    ROOT / "script/creator/mod_manager.gd",
]


def main() -> int:
    failures = []
    theme = ROOT / "script/creator/creator_ui.gd"
    if not theme.exists():
        failures.append("creator_ui.gd missing")
    for path in FILES:
        text = path.read_text(encoding="utf-8")
        for needle in ("_creator_ui.install(self)", "_creator_ui.bind_responsive(self, _apply_responsive_layout)", "func _apply_responsive_layout"):
            if needle not in text:
                failures.append(f"{path.name}: {needle}")
    map_text = (ROOT / "script/creator/map_editor.gd").read_text(encoding="utf-8")
    if "left_width = 320.0" not in map_text or "right_width = 280.0" not in map_text:
        failures.append("1280x960 dock profile missing")
    if "width < 1500.0" not in map_text:
        failures.append("intermediate dock profile missing")
    print(f"CREATOR_UI_CHECK files={len(FILES)} failures={len(failures)}")
    for failure in failures:
        print("FAIL", failure)
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
