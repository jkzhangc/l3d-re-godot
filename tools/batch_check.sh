#!/bin/bash
# A6 单机 harness 批跑，默认全量，支持按改动范围选择。
LOG=.workbuddy/tmp/batch_all.log
GODOT="D:/Godot_v4.6.3-stable_win64.exe/Godot_v4.6.3-stable_win64_console.exe"
> "$LOG"

# ★config.json 兜底快照（2026-09-30）：桌面端 `Global.save_config()` 写的是 res://config.json，
# 而任何实例化 `title_screen.tscn` 的用例都会在 _ready 里触发
# `_maybe_show_update_log_on_first_launch()` → 把 `changelog_seen_version` 写成当前
# `CHANGELOG_VERSION_TEXT`。用例各自备份还原是「各自负责」，总有漏网的（本轮实测过）。
# 这里做**单点兜底**：整批跑完一律把 config.json 恢复成跑之前的样子。
# ⚠ 若确实要保留用例产生的 config 变化，跑完手工处理，别去掉这段。
CFG=config.json
CFG_BAK=.workbuddy/tmp/.batch_config_backup.json
if [ -f "$CFG" ]; then cp "$CFG" "$CFG_BAK"; fi

pass=0
fail=0
failed=""
# 用法：
#   bash .workbuddy/tmp/batch_check.sh --changed
#   bash .workbuddy/tmp/batch_check.sh state_check weapon_check
#   bash .workbuddy/tmp/batch_check.sh                 # 全量
# --changed 根据 tools/test_manifest.json 和 git diff 选择 L1 测试。
if [ "$1" = "--changed" ]; then
  shift
  _selected=$(python tools/select_tests.py --changed)
  if [ -z "$_selected" ]; then
    echo "（按改动范围：没有匹配的 Godot 用例，跳过）"
    exit 0
  fi
  set --
  while IFS= read -r _n; do
    [ -n "$_n" ] && set -- "$@" ".workbuddy/tmp/${_n}.tscn"
  done <<EOF
$_selected
EOF
  echo "（按改动范围：$# 套）"
elif [ $# -gt 0 ]; then
  _sel=""
  for _n in "$@"; do
    _n="${_n%.tscn}"
    _n="${_n#.workbuddy/tmp/}"
    _sel="$_sel .workbuddy/tmp/${_n}.tscn"
  done
  # shellcheck disable=SC2086
  set -- $_sel
  echo "（只跑指定用例：$# 套）"
else
  set -- .workbuddy/tmp/*_check.tscn
  echo "（全量：$# 套）"
fi
for t in "$@"; do
  name=$(basename "$t" .tscn)
  echo "### $name" >> "$LOG"
  cfg_md5_before=$(md5sum "$CFG" 2>/dev/null | cut -d' ' -f1)
  timeout 120 "$GODOT" --headless --path . "res://.workbuddy/tmp/${name}.tscn" >> "$LOG" 2>&1
  code=$?
  cfg_md5_after=$(md5sum "$CFG" 2>/dev/null | cut -d' ' -f1)
  if [ "$cfg_md5_before" != "$cfg_md5_after" ]; then
    echo "  ⚠ CONFIG_LEAK：该用例改写了 config.json（$cfg_md5_before → $cfg_md5_after）" >> "$LOG"
    echo "LEAK $name"
  fi
  if [ $code -eq 0 ]; then
    pass=$((pass+1))
    echo "OK   $name"
  else
    fail=$((fail+1))
    failed="$failed $name"
    echo "FAIL $name exit=$code"
  fi
done
if [ -f "$CFG_BAK" ]; then
  cp "$CFG_BAK" "$CFG"
  echo "（config.json 已恢复批跑前的快照）"
fi

echo "=== BATCH: $pass pass / $fail fail ==="
if [ -n "$failed" ]; then
  echo "failed:$failed"
fi
