#!/usr/bin/env python3
"""Select a small smoke-test set from the current git diff.

Usage:
  python tools/select_tests.py --changed
  python tools/select_tests.py --changed --verbose

The selector is advisory. Cross-cutting changes still require the full suite
before commit or release.
"""
from __future__ import annotations
import argparse, fnmatch, json, subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MANIFEST = ROOT / "tools" / "test_manifest.json"

def changed_files() -> list[str]:
    result = subprocess.run(
        ["git", "-c", "gc.auto=0", "-c", "gc.autoDetach=false", "-c", "maintenance.auto=false",
         "diff", "--name-only", "HEAD", "--"],
        cwd=ROOT, text=True, encoding="utf-8", errors="replace", capture_output=True, check=True,
    )
    files = [line.strip().replace("\\", "/") for line in result.stdout.splitlines() if line.strip()]
    untracked = subprocess.run(
        ["git", "ls-files", "--others", "--exclude-standard"],
        cwd=ROOT, text=True, encoding="utf-8", errors="replace", capture_output=True, check=True,
    )
    files.extend(line.strip().replace("\\", "/") for line in untracked.stdout.splitlines() if line.strip())
    return sorted(set(files))

def matches(pattern: str, path: str) -> bool:
    if pattern.endswith("/**"):
        return path.startswith(pattern[:-3])
    return fnmatch.fnmatch(path, pattern)

def existing_tests(names: list[str]) -> list[str]:
    out = []
    for name in names:
        if (ROOT / ".workbuddy" / "tmp" / f"{name}.tscn").exists():
            out.append(name)
    return out

def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--changed", action="store_true")
    parser.add_argument("--verbose", action="store_true")
    args = parser.parse_args()
    if not args.changed:
        parser.error("目前只支持 --changed")
    manifest = json.loads(MANIFEST.read_text(encoding="utf-8-sig"))
    files = changed_files()
    selected: set[str] = set()
    source_change = False
    for path in files:
        if path.startswith(("script/", "scene/", "object/", "enemys/", "project.godot")):
            source_change = True
        for rule in manifest["rules"]:
            if matches(rule["pattern"], path):
                selected.update(rule["tests"])
    if source_change and not selected:
        selected.update(manifest["fallback_for_source_changes"])
    tests = existing_tests(sorted(selected))
    if args.verbose:
        print(f"changed_files={len(files)}")
        print("selected_tests=" + (" ".join(tests) if tests else "(none)"))
    else:
        print("\n".join(tests))
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
