#!/usr/bin/env python3
"""Build the Creative Workshop catalog backed by the RM2K3-derived 2x assets.

The existing campaign catalog remains the semantic source of truth. This builder keeps its
stable tile_id/revision values, switches file-backed atlas entries to the original art paths,
and records the converted A1-A4/roof/wall/waterfall assets in a machine-checkable manifest.
"""
from __future__ import annotations

import hashlib
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "object/creator/campaign_tile_catalog.json"
OUTPUT = ROOT / "object/creator/original_campaign_tile_catalog.json"
AUTO_DIR = ROOT / "art/Tilesets/rm2k3_auto/autotiles"
ASSET_MANIFEST = ROOT / "object/creator/original_tile_assets.json"


def rel(path: Path) -> str:
    return "res://" + path.relative_to(ROOT).as_posix()


def build_manifest() -> dict:
    assets = []
    reports = sorted(AUTO_DIR.glob("*_A1A4_report.json"))
    for report_path in reports:
        report = json.loads(report_path.read_text(encoding="utf-8"))
        stem = report_path.name.removesuffix("_A1A4_report.json")
        bands = report.get("bands", {})
        for band, band_doc in bands.items():
            patterns = AUTO_DIR / str(band_doc.get("patterns", ""))
            if not patterns.exists():
                raise RuntimeError(f"缺失自动图块产物: {patterns}")
            assets.append({
                "id": f"rm2k3.{stem}.{band}.patterns",
                "kind": "autotile_patterns",
                "band": band,
                "source": rel(patterns),
                "tile_size": int(report.get("tile_size", 32)),
                "variant_count": 48,
                "scale": int(report.get("scale", 2)),
                "semantic": "roof_wall" if band in ("A3", "A4") else "ground_autotile",
            })
            for key, item in band_doc.items():
                if not key.endswith("_frames") or not isinstance(item, dict):
                    continue
                frame_path = AUTO_DIR / str(item.get("file", ""))
                if not frame_path.exists():
                    raise RuntimeError(f"缺失动画图块产物: {frame_path}")
                assets.append({
                    "id": f"rm2k3.{stem}.{key}",
                    "kind": "animated_autotile",
                    "band": band,
                    "source": rel(frame_path),
                    "tile_size": int(item.get("tile_size_px", report.get("tile_size", 32))),
                    "frames": int(item.get("frames", 0)),
                    "semantic": "water" if "water" in key and "fall" not in key else "waterfall",
                })
    if not assets:
        raise RuntimeError("没有发现 RM2K3 自动图块转换产物")
    return {
        "schema_version": 1,
        "source": "RM2K3-derived art/Tilesets assets",
        "scale": 2,
        "tile_size": 32,
        "nearest_neighbor": True,
        "coverage": "campaign_tile_catalog maps/tilesets",
        "assets": assets,
    }


def build_catalog() -> dict:
    doc = json.loads(SOURCE.read_text(encoding="utf-8"))
    doc["catalog_id"] = "base.original_campaign_tiles"
    doc["catalog_version"] = "2"
    doc["generator"] = "res://tools/build_original_campaign_tile_catalog.py"
    doc["note"] = (
        "创意工坊原作图块目录。tile_id/revision 沿用战役目录，文件型图块优先使用 "
        "art/Tilesets 中的 RM2K3 2 倍最近邻素材；屋顶/墙壁/A1 水面/A2 瀑布转换产物见 original_tile_assets.json。"
    )
    for tile in doc.get("tiles", []):
        display = tile.get("display", {})
        path = str(display.get("texture_path", ""))
        primary = tile.get("primary", {})
        if path.startswith("res://") and "::" not in path and (ROOT / path[6:]).exists():
            primary["tileset"] = ""
            primary["source_id"] = 0
            primary["texture_path"] = path
            tile["primary"] = primary
            tile["original_source"] = {
                "kind": "rm2k3_2x_atlas",
                "path": path,
                "tile_size": 32,
                "scale": 2,
                "resampling": "nearest",
            }
        else:
            tile["original_source"] = {
                "kind": "campaign_tileset_embedded",
                "path": path,
                "tile_size": 32,
                "scale": 2,
                "resampling": "nearest",
            }
    manifest = build_manifest()
    doc["original_assets"] = {
        "manifest": "res://object/creator/original_tile_assets.json",
        "count": len(manifest["assets"]),
        "tile_size": 32,
        "scale": 2,
        "nearest_neighbor": True,
    }
    raw = json.dumps(doc, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
    doc["catalog_hash"] = hashlib.sha256(raw.encode("utf-8")).hexdigest()
    return doc, manifest


def main() -> None:
    catalog, manifest = build_catalog()
    OUTPUT.write_text(json.dumps(catalog, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    ASSET_MANIFEST.write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    actual = sum(1 for tile in catalog["tiles"] if tile.get("original_source", {}).get("kind") == "rm2k3_2x_atlas")
    print(f"ORIGINAL_CATALOG_RESULT tiles={len(catalog['tiles'])} file_backed={actual} assets={len(manifest['assets'])} maps={catalog['counts']['maps']} tilesets={catalog['counts']['tilesets']}")


if __name__ == "__main__":
    main()
