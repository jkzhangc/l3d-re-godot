"""0.49 release metadata and historical changelog preservation checks (no game/config writes)."""
import hashlib
from pathlib import Path
import re
import unittest

from package_release import read_version, validate_changelog_version

ROOT = Path(__file__).resolve().parents[1]
SOURCE = (ROOT / "script/title_screen.gd").read_text(encoding="utf-8")
BODY = re.search(r'const CHANGELOG_BODY := """(.*?)"""', SOURCE, re.S).group(1)


class ReleaseChangelogCheck(unittest.TestCase):
    def test_release_version(self):
        self.assertEqual(read_version(), "0.49")

    def test_seen_version_date(self):
        self.assertIn('const CHANGELOG_VERSION_TEXT := "v0.49（2026-12-28）"', SOURCE)

    def test_history_is_byte_preserved(self):
        history = BODY[BODY.index("【v0.48 · 新增】"):]
        self.assertEqual(hashlib.sha256(history.encode("utf-8")).hexdigest(),
                         "c37783f54337b1f7ee0f455b8b4041909bdfeb79c4c45e6274a45e84ae52ccc7")

    def test_all_versions_remain_in_order(self):
        versions = list(dict.fromkeys(re.findall(r"【(v[0-9.]+) · ", BODY)))
        self.assertEqual(versions, ["v0.49", "v0.48", "v0.47", "v0.46", "v0.45", "v0.44", "v0.43"])

    def test_rejects_stale_seen_key(self):
        with self.assertRaises(SystemExit):
            validate_changelog_version("0.49", SOURCE.replace('v0.49（2026-12-28）', 'v0.46（2026-11-22）'))

    def test_rejects_stale_latest_body(self):
        with self.assertRaises(SystemExit):
            validate_changelog_version("0.49", SOURCE.replace('"""【v0.49', '"""【v0.47', 1))

    def test_rejects_stale_project_version(self):
        with self.assertRaises(SystemExit):
            validate_changelog_version("0.46", SOURCE)

    def test_combat_feedback_notes_in_current_version(self):
        latest = BODY[BODY.index("【v0.47 · 新增】"):BODY.index("【v0.46 · 新增】")]
        for feature in ["霰弹枪", "多方向画面震动", "1.5 秒", "颈部喷血特效", "单人和联机均生效", "正面承伤"]:
            self.assertIn(feature, latest)

    def test_fire_and_poison_notes_in_current_version(self):
        latest = BODY[BODY.index("【v0.47 · 新增】"):BODY.index("【v0.46 · 新增】")]
        for feature in ["地图火堆", "每半秒 15 点", "96～200", "256", "持续受火"]:
            self.assertIn(feature, latest)

    def test_prison_special_and_touch_notes(self):
        latest = BODY[BODY.index("【v0.47 · 新增】"):BODY.index("【v0.46 · 新增】")]
        for feature in ["灭火瓶耗尽", "猎杀者突击", "蜘蛛首领", "关闭机关碰撞", "手机切后台"]:
            self.assertIn(feature, latest)

    def test_release_notes_are_player_facing(self):
        latest = BODY[:BODY.index("【v0.47 · 新增】")]
        for word in ["tres", "RPC", "Host", "NetworkWorld", "checks=", "测试通过", "导出字段"]:
            self.assertNotIn(word, latest)

    def test_v049_player_updates(self):
        latest = BODY[:BODY.index("【v0.48 · 新增】")]
        for feature in ["16:9", "4:3", "海报", "抗锯齿", "自定义按键", "不透明度", "逆袭形态",
                        "创作工坊", "房主", "准备", "聊天框", "屏外生成", "肾上腺素"]:
            self.assertIn(feature, latest)

    def test_v048_bugfixes_and_unfinished_character(self):
        latest = BODY[BODY.index("【v0.48 · 新增】"):BODY.index("【v0.47 · 新增】")]
        for feature in ["哆啦A梦", "尚未完成", "调试预览", "安全屋", "弹药", "绿色草药", "矿泉水", "不能放进背包"]:
            self.assertIn(feature, latest)

    def test_both_export_names_match_version(self):
        preset_path = ROOT / "export_presets.cfg"
        if not preset_path.exists():
            self.skipTest("Local export presets are intentionally excluded from Git")
        presets = preset_path.read_text(encoding="utf-8")
        self.assertIn('export_path="release/l3dre_v0.49.exe"', presets)
        self.assertIn('export_path="release/l3dre_v0.49.apk"', presets)


if __name__ == "__main__":
    unittest.main()
