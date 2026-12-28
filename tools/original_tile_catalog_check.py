#!/usr/bin/env python3
"""Gate for the original RM2K3 tile catalog and converted animated assets."""
from __future__ import annotations

import json
from pathlib import Path
from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
CATALOG = ROOT / "object/creator/original_campaign_tile_catalog.json"
MANIFEST = ROOT / "object/creator/original_tile_assets.json"


def main() -> int:
    catalog = json.loads(CATALOG.read_text(encoding="utf-8"))
    manifest = json.loads(MANIFEST.read_text(encoding="utf-8"))
    failures: list[str] = []
    if catalog.get("catalog_id") != "base.original_campaign_tiles":
        failures.append("catalog_id")
    if catalog.get("counts", {}).get("maps") != 31:
        failures.append("campaign map coverage")
    if catalog.get("counts", {}).get("tilesets") != 60:
        failures.append("campaign tileset coverage")
    if catalog.get("original_assets", {}).get("scale") != 2:
        failures.append("catalog scale")
    if not catalog.get("original_assets", {}).get("nearest_neighbor", False):
        failures.append("nearest-neighbor marker")
    tile_size_bad = [t.get("tile_id") for t in catalog.get("tiles", []) if t.get("original_source", {}).get("tile_size") != 32]
    if tile_size_bad:
        failures.append(f"tile size entries={len(tile_size_bad)}")
    seen = set()
    for asset in manifest.get("assets", []):
        asset_id = asset.get("id", "")
        if asset_id in seen:
            failures.append(f"duplicate asset id {asset_id}")
        seen.add(asset_id)
        path = ROOT / str(asset.get("source", "")).removeprefix("res://")
        if not path.exists():
            failures.append(f"missing {path}")
            continue
        with Image.open(path) as image:
            if asset.get("tile_size") != 32:
                failures.append(f"{asset_id} tile_size")
            if asset.get("kind") == "animated_autotile" and asset.get("frames") != 3:
                failures.append(f"{asset_id} frames")
            if image.width % 32 or image.height % 32:
                failures.append(f"{asset_id} dimensions {image.size}")
    bands = {a.get("band") for a in manifest.get("assets", [])}
    for band in ("A1", "A2", "A3", "A4"):
        if band not in bands:
            failures.append(f"missing band {band}")
    print(f"ORIGINAL_TILE_CATALOG_CHECK maps={catalog.get('counts', {}).get('maps')} tilesets={catalog.get('counts', {}).get('tilesets')} tiles={len(catalog.get('tiles', []))} assets={len(manifest.get('assets', []))} failures={len(failures)}")
    for failure in failures:
        print("FAIL", failure)
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
