#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""convert_sakuya_fx_sheets.py — 咲夜技能斩击/冲击波素材转换与图集合并

源：`未使用素材/` 里的 RM2K3 1x 图片（纯色底，非透明）：
  · Ｎソードショウダウン０１-０８（+ B / C）   —— 咲夜双持刀攻击图（ショウダウン用）
  · 赤姫ショウダウン(剣) ０１-０８（+ B / C）   —— レッドクイーン ショウダウン（普通）
  · 赤姫ショウダウン(炎剣) ０１-０８（+ B / C） —— レッドクイーン ショウダウン（炎剣）
  · マキシマムベット１-４.bmp                  —— マキシマムベッド 方向别冲击波（80x80）

处理（与 tools/convert_melee_attack_frames.py 同一套）：
  1. 四边 flood fill 去背景（容差 26）+ 精确同色内洞清理
  2. 最近邻放大 2 倍（项目角色帧 = RM2K3 2x）
  3. 逐帧输出到 `art/WeaponAttack/<族>/`，并合并成 **4 列 × 4 行** 图集：
        列：構え(01-04) / 斬撃(05-08) / 追撃(05B-08B) / 余波(05C-08C)
        行：下 / 左 / 右 / 上（与原作事件 #446/#449 的方向映射一致：
            下=01/05/05B/05C、左=02/06/…、右=03/07/…、上=04/08/…）
     单格 212×148（= 106×74 的 2x，居中放置 104×74→208×148 的帧）。

用法：python tools/convert_sakuya_fx_sheets.py
"""
from collections import deque
from pathlib import Path

import numpy as np
from PIL import Image

ROOT = Path(r"D:\!bird's-eye-view-arpg-test-\l3d-re-godot")
SRC = ROOT / "未使用素材"
OUT = ROOT / "art" / "WeaponAttack"
SCALE = 2
TOL = 26
FULL = "０１２３４５６７８９"


def fw(n: int) -> str:
    return "".join(FULL[int(c)] for c in "%02d" % n)


def strip_bg(arr: np.ndarray) -> np.ndarray:
    """四边 flood fill 去纯色底；返回透明底 RGBA。"""
    h, w = arr.shape[:2]
    if arr[:, :, 3].min() < 250 and arr[0:3, 0:3, 3].mean() < 8:
        return arr
    rgb = arr[:, :, :3].astype(int)
    border = np.concatenate([rgb[0, :, :], rgb[h - 1, :, :], rgb[:, 0, :], rgb[:, w - 1, :]])
    cols, counts = np.unique(border, axis=0, return_counts=True)
    bg = cols[int(counts.argmax())]
    dist = np.sqrt(((rgb - bg) ** 2).sum(axis=2))
    near = dist <= TOL
    reach = np.zeros((h, w), dtype=bool)
    dq = deque()
    for x in range(w):
        for y in (0, h - 1):
            if near[y, x] and not reach[y, x]:
                reach[y, x] = True
                dq.append((y, x))
    for y in range(h):
        for x in (0, w - 1):
            if near[y, x] and not reach[y, x]:
                reach[y, x] = True
                dq.append((y, x))
    while dq:
        y, x = dq.popleft()
        for ny, nx in ((y - 1, x), (y + 1, x), (y, x - 1), (y, x + 1)):
            if 0 <= ny < h and 0 <= nx < w and near[ny, nx] and not reach[ny, nx]:
                reach[ny, nx] = True
                dq.append((ny, nx))
    out = arr.copy()
    out[reach, 3] = 0
    out[dist == 0, 3] = 0
    return out


def load_scaled(path: Path) -> Image.Image:
    im = Image.open(path).convert("RGBA")
    arr = strip_bg(np.array(im))
    out = Image.fromarray(arr).resize((im.width * SCALE, im.height * SCALE), Image.NEAREST)
    return out


def convert_family(src_prefix: str, out_family: str) -> list[Path]:
    """转换一族 01-08 + B/C 帧；返回处理的源文件列表。"""
    src_files = sorted(p for p in SRC.iterdir()
                       if p.suffix.lower() == ".png" and p.stem.startswith(src_prefix))
    dst = OUT / out_family
    dst.mkdir(parents=True, exist_ok=True)
    kept = []
    for p in src_files:
        rest = p.stem[len(src_prefix):]
        ok = len(rest) == 2 and all(c in FULL for c in rest)
        if len(rest) == 3 and all(c in FULL for c in rest[:2]) and rest[2] in ("B", "C", "Ｂ", "Ｃ"):
            ok = True
        if not ok:
            continue
        img = load_scaled(p)
        ## 源文件名 B/C 后缀半角全角混用（０５B / ０５Ｃ）→ 统一成半角 B/C 输出
        norm_rest = rest[:2] + ("B" if rest[2] in ("B", "Ｂ") else "C") if len(rest) == 3 else rest
        img.save(dst / (out_family + norm_rest + ".png"))
        kept.append(p)
    return kept


def build_sheet(out_family: str) -> Path:
    """4 列（構え/斬撃/追撃/余波）× 4 行（下/左/右/上）合并图集。"""
    src_dir = OUT / out_family
    cols_spec = [("", [1, 2, 3, 4]), ("", [5, 6, 7, 8]),
                 ("B", [5, 6, 7, 8]), ("C", [5, 6, 7, 8])]
    # 原作方向映射：下=01/05、左=02/06、右=03/07、上=04/08
    rows_dirs = ["下", "左", "右", "上"]
    cell_w, cell_h = 106 * SCALE, 74 * SCALE
    sheet = Image.new("RGBA", (cell_w * 4, cell_h * 4), (0, 0, 0, 0))
    for ci, (suffix, nums) in enumerate(cols_spec):
        for ri in range(4):
            num = nums[ri]
            p = src_dir / (out_family + fw(num) + suffix + ".png")
            if not p.exists():
                print("  !! 缺帧", p.name)
                continue
            img = Image.open(p).convert("RGBA")
            x = ci * cell_w + (cell_w - img.width) // 2
            y = ri * cell_h + (cell_h - img.height) // 2
            sheet.alpha_composite(img, (x, y))
    out = src_dir / (out_family + "_attack1.png")
    sheet.save(out)
    print("  图集 %s (%dx%d, 4列構え/斬撃/追撃/余波 × 4行下/左/右/上)" % (out.relative_to(ROOT), sheet.width, sheet.height))
    return out


def convert_maxbed() -> None:
    """マキシマムベット１-４（1=下 2=左 3=右 4=上）→ 2x 透明底 160×160。"""
    dst = OUT / "マキシマムベッド"
    dst.mkdir(parents=True, exist_ok=True)
    for i in range(1, 5):
        p = SRC / ("マキシマムベット%s.bmp" % chr(0xFF10 + i))
        if not p.exists():
            print("  !! 缺文件", p)
            continue
        img = load_scaled(p)
        img.save(dst / ("マキシマムベッド%s.png" % chr(0xFF10 + i)))
    print("  输出 %s（4 帧 160×160）" % dst.relative_to(ROOT))


def main() -> None:
    for prefix in ["Ｎソードショウダウン", "赤姫ショウダウン(剣)", "赤姫ショウダウン(炎剣)"]:
        kept = convert_family(prefix, prefix)
        print("%s：%d 帧" % (prefix, len(kept)))
        build_sheet(prefix)
    convert_maxbed()


if __name__ == "__main__":
    main()
