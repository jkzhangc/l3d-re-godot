#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""dump_event_code.py — 把原作 RM2K3 公共事件命令解码成可读伪代码。

与 `dump_orig_comments.py`（只导出名称+注釈）互补：本工具把命令流逐条翻译成
「IF / ELSE / 变量赋值 / 调用公共事件 / 播放音效 / HP・SP 增减 / 等待」等
可读文本，便于回查原作机制（例如咲夜的 SA、觉醒、连段数值）。

用法：
    python tools/rm2k3_map_restore/dump_event_code.py 430
    python tools/rm2k3_map_restore/dump_event_code.py 430 431 440-452
    python tools/rm2k3_map_restore/dump_event_code.py --name 咲夜
    python tools/rm2k3_map_restore/dump_event_code.py 440 --out outputs/orig_db/ce440.txt

依赖：
    - 原作 `D:/15.L3D/RPG_RT.ldb`（可用环境变量 L3D_GAME_DIR 覆盖）
    - `tools/rm2k3_map_restore/_switch_var_names.txt`（开关/变量名，缺省则只显示编号）
"""
import argparse
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import dump_orig_events as D  # noqa: E402

GAME_DIR = os.environ.get("L3D_GAME_DIR", "D:/15.L3D")
NAME_FILE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "_switch_var_names.txt")

## EasyRPG 的 CheckOperator 顺序（12010 params[4]）。
CMP_OPS = {0: "==", 1: ">=", 2: "<=", 3: ">", 4: "<", 5: "!="}
## 10220 params[3]。
VAR_OPS = {0: "=", 1: "+=", 2: "-=", 3: "*=", 4: "/=", 5: "%="}
## 10220 params[4] 的常用操作数类型。
ACTOR_PROPS = {0: "等级", 1: "经验", 2: "当前HP", 3: "当前SP", 4: "最大HP", 5: "最大SP",
               6: "攻击力", 7: "防御力", 8: "智力", 9: "敏捷", 10: "武器ID",
               11: "盾ID", 12: "防具ID", 13: "头盔ID", 14: "饰品ID"}
EVENT_PROPS = {0: "地图ID", 1: "X", 2: "Y", 3: "朝向", 4: "屏X", 5: "屏Y"}
DIRS = {0: "下", 1: "左", 2: "右", 3: "上"}


def load_names():
    sw, var = {}, {}
    if not os.path.exists(NAME_FILE):
        return sw, var
    cur = None
    with open(NAME_FILE, encoding="utf-8") as f:
        for line in f:
            line = line.rstrip("\n")
            if line.startswith("==== 开关"):
                cur = sw
                continue
            if line.startswith("==== 变量"):
                cur = var
                continue
            if cur is None:
                continue
            m = re.match(r"\s*(?:开关|变量)\[(\d+)\] = (.*)", line)
            if m:
                cur[int(m.group(1))] = m.group(2)
    return sw, var


def sname(sw, i):
    n = sw.get(i)
    return "开关[%d:%s]" % (i, n) if n else "开关[%d]" % i


def vname(var, i):
    n = var.get(i)
    return "变量[%d:%s]" % (i, n) if n else "变量[%d]" % i


def actor_name(aid):
    ## 原作我方角色 actor 编号（从公共事件用法归纳，未确认的保留编号）。
    return {1: "のび太", 2: "ジャイアン", 3: "しずか", 4: "スネ夫",
            21: "咲夜"}.get(aid, "Actor%d" % aid)


def expr(var, params, p2, p3):
    """ValueOrVariable(mode, value)。"""
    if p2 == 0:
        return str(params[p3])
    return vname(var, params[p3])


def decode_cond(c, sw, var):
    p = c["params"]
    t = p[0] if p else -1
    if t == 0:
        return "IF %s 为 %s" % (sname(sw, p[1]), "ON" if p[2] == 0 else "OFF")
    if t == 1:
        op = CMP_OPS.get(p[4], "op%d" % p[4])
        rhs = ("%s" % vname(var, p[3])) if p[2] != 0 else str(p[3])
        return "IF %s %s %s" % (vname(var, p[1]), op, rhs)
    if t == 4:
        return "IF 持有道具[%d]" % p[1] if p[2] == 0 else "IF 未持有道具[%d]" % p[1]
    if t == 5:
        return "IF 角色[%d] 条件%d(%s)" % (p[1], p[2], p[3:])
    if t == 6:
        return "IF 事件[%d].朝向 == %s" % (p[1], DIRS.get(p[2], p[2]))
    return "IF ?type%d %s" % (t, p)


def decode_var(c, var):
    p = c["params"]
    # 标准 2k3 结构：[0]目标模式 [1]起 [2]止 [3]运算 [4]操作数类型 [5][6]参数
    start = p[1]
    end = p[2]
    op = VAR_OPS.get(p[3], "op%d" % p[3])
    ot = p[4]
    lhs = vname(var, start) if start == end else "%s..%s" % (vname(var, start), vname(var, end))
    if ot == 0:
        rhs = str(p[5])
    elif ot == 1:
        rhs = vname(var, p[5])
    elif ot == 2:
        rhs = "间接[%s]" % vname(var, p[5])
    elif ot == 3:
        rhs = "RND(%d..%d)" % (p[5], p[6])
    elif ot == 4:
        rhs = "道具[%d].%s" % (p[5], {0: "数量", 1: "装备数"}.get(p[6], p[6]))
    elif ot == 5:
        rhs = "角色[%s].%s" % (actor_name(p[5]), ACTOR_PROPS.get(p[6], "op%d" % p[6]))
    elif ot == 6:
        rhs = "事件[%d].%s" % (p[5], EVENT_PROPS.get(p[6], "op%d" % p[6]))
    elif ot == 7:
        rhs = "系统.%s" % {0: "金钱", 1: "计时器1", 2: "队伍人数", 3: "存档数"}.get(p[5], "op%d" % p[5])
    else:
        rhs = "?%s" % p[4:]
    return "%s %s %s" % (lhs, op, rhs)


def decode_switch(c, sw):
    p = c["params"]
    start, end, mode = p[1], p[2], p[3]
    target = sname(sw, start) if start == end else "%s..%s" % (sname(sw, start), sname(sw, end))
    verb = {0: "ON", 1: "OFF", 2: "翻转"}.get(mode, "mode%d" % mode)
    return "%s = %s" % (target, verb)


def decode_hp_sp(c, var, label):
    p = c["params"]
    # [0]目标模式(0=全体 1=按ID 2=变量ID) [1]ID [2]是否减 [3]值类型 [4]值 [5]致死(仅HP)
    mode = p[0]
    if mode == 0:
        who = "全体"
    elif mode == 1:
        who = actor_name(p[1])
    else:
        who = "角色[%s]" % vname(var, p[1])
    val = expr(var, p, p[3], 4)
    sign = "-" if p[2] != 0 else "+"
    lethal = " (可致死)" if label == "HP" and len(p) > 5 and p[5] != 0 else ""
    return "%s%s %s%s%s" % (who, label, sign, val, lethal)


def decode_sprite(c):
    p = c["params"]
    s = c["str"] or b""
    return "角色[%s].行走图 = %s idx=%s" % (actor_name(p[0]), D.dec(s), p[1] if len(p) > 1 else "?")


def decode_command(c, sw, var, ce_names, evs):
    code = c["code"]
    p = c["params"]
    raw = c["str"] or b""
    if code in (12410, 22410):
        return "# " + D.dec(raw)
    if code in (10110, 20110):
        return '说: "%s"' % D.dec(raw).replace("\n", "\\n")
    if code == 10130:
        return "脸图: %s" % D.dec(raw)
    if code == 10:
        return None
    if code == 0:
        return None
    if code == 12010:
        return decode_cond(c, sw, var)
    if code == 22010:
        return "ELSE"
    if code == 22011:
        return "END IF"
    if code == 12210:
        return "LOOP"
    if code == 22210:
        return "END LOOP"
    if code == 12220:
        return "BREAK"
    if code == 12310:
        return "RETURN"
    if code == 10210:
        return decode_switch(c, sw)
    if code == 10220:
        return decode_var(c, var)
    if code == 10460:
        return decode_hp_sp(c, var, "HP")
    if code == 10470:
        return decode_hp_sp(c, var, "SP")
    if code == 10630:
        return decode_sprite(c)
    if code == 11410:
        if len(p) == 1 or (len(p) > 1 and p[1] == 0):
            return "WAIT %s" % (p[0] * 0.1)
        return "WAIT 按键" if p[1] == 1 else "WAIT raw %s" % p
    if code == 11550:
        return 'SE "%s" vol=%s tempo=%s bal=%s' % (D.dec(raw), *((p + [0, 0, 0])[:3]))
    if code == 12330:
        if len(p) >= 2:
            cid = p[1]
            nm = ce_names.get(cid, "")
            return "CALL 公共事件#%d %s" % (cid, nm)
        return "CALL raw %s" % p
    if code == 11610:
        return "按键输入 → %s (等待=%s)" % (vname(var, p[0]), p[1] if len(p) > 1 else "?")
    if code == 11210:
        return "播放战斗动画 id=%s 目标事件=%s" % (p[0] if p else "?", p[1] if len(p) > 1 else "?")
    if code == 11110:
        return '显示图片 id=%s "%s" params=%s' % (p[0] if p else "?", D.dec(raw), p[1:])
    if code == 11130:
        return "消除图片 id=%s" % (p[0] if p else "?")
    if code == 11330:
        return "移动路线 event=%s freq=%s params=%s" % (
            p[0] if p else "?", p[1] if len(p) > 1 else "?", p[2:])
    if code == 10920:
        return "取事件ID x=%s y=%s → %s" % (p[1] if len(p) > 1 else "?", p[2] if len(p) > 2 else "?",
                                         vname(var, p[3]) if len(p) > 3 else "?")
    if code == 11960:
        return "菜单权限: %s" % p
    return "CMD%d %s" % (code, p)


def decode_event(ev, sw, var, ce_names, evs):
    out = []
    out.append("==== #%d %s (trigger=%s, %d 条) ====" % (
        ev["id"], D.dec(ev["name"]), ev["trigger"], len(ev["cmds"])))
    for i, c in enumerate(ev["cmds"]):
        line = decode_command(c, sw, var, ce_names, evs)
        if line is None:
            continue
        # 注释的续行去掉缩进变化，保持一层
        if c["code"] in (22410,):
            out.append("  " * max(c["indent"], 0) + "  " + line)
        else:
            out.append("  " * max(c["indent"], 0) + line)
    return "\n".join(out)


def parse_ids(tokens, evs):
    ids = []
    for tok in tokens:
        if "-" in tok:
            a, b = tok.split("-", 1)
            ids.extend(range(int(a), int(b) + 1))
        elif tok.isdigit():
            ids.append(int(tok))
    return [i for i in ids if i in evs]


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("ids", nargs="*", help="事件号 / 区间（如 430 440-452）")
    ap.add_argument("--name", default="", help="按事件名关键字筛选")
    ap.add_argument("--out", default="", help="输出文件（UTF-8）；缺省打印到 stdout")
    args = ap.parse_args()

    sw, var = load_names()
    evs_list = D.ldb_common_events(os.path.join(GAME_DIR, "RPG_RT.ldb"))
    evs = {ev["id"]: ev for ev in evs_list}
    ce_names = {ev["id"]: D.dec(ev["name"]) for ev in evs_list}

    if args.name:
        picked = [ev for ev in evs_list if args.name in D.dec(ev["name"])]
    else:
        picked = [evs[i] for i in parse_ids(args.ids, evs)]
    text = "\n\n".join(decode_event(ev, sw, var, ce_names, evs) for ev in picked)
    if args.out:
        os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
        with open(args.out, "w", encoding="utf-8", newline="\n") as f:
            f.write(text + "\n")
        print("wrote %s (%d 条事件)" % (args.out, len(picked)))
    else:
        print(text)


if __name__ == "__main__":
    main()
