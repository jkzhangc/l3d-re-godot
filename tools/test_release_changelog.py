"""0.47 release metadata and historical changelog preservation checks (no game/config writes)."""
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
        self.assertEqual(read_version(), "0.47")

    def test_seen_version_date(self):
        self.assertIn('const CHANGELOG_VERSION_TEXT := "v0.47（2026-11-29）"', SOURCE)

    def test_history_is_byte_preserved(self):
        history = BODY[BODY.index("【v0.46 · 新增】"):]
        self.assertEqual(hashlib.sha256(history.encode("utf-8")).hexdigest(),
                         "6779173e536218fe00125527f13f7fb19f81edb2d6ce627d5db7a01632060895")

    def test_all_versions_remain_in_order(self):
        versions = list(dict.fromkeys(re.findall(r"【(v[0-9.]+) · ", BODY)))
        self.assertEqual(versions, ["v0.47", "v0.46", "v0.45", "v0.44", "v0.43"])

    def test_rejects_stale_seen_key(self):
        with self.assertRaises(SystemExit):
            validate_changelog_version("0.47", SOURCE.replace('v0.47（2026-11-29）', 'v0.46（2026-11-22）'))

    def test_rejects_stale_latest_body(self):
        with self.assertRaises(SystemExit):
            validate_changelog_version("0.47", SOURCE.replace('"""【v0.47', '"""【v0.46', 1))

    def test_rejects_stale_project_version(self):
        with self.assertRaises(SystemExit):
            validate_changelog_version("0.46", SOURCE)

    def test_combat_feedback_notes_in_current_version(self):
        latest = BODY[:BODY.index("【v0.46 · 新增】")]
        for feature in ["霰弹枪", "多方向画面震动", "1.5 秒", "颈部喷血特效", "单人和联机均生效", "正面承伤"]:
            self.assertIn(feature, latest)

    def test_fire_and_poison_notes_in_current_version(self):
        latest = BODY[:BODY.index("【v0.46 · 新增】")]
        for feature in ["地图火堆", "每半秒 15 点", "96～200", "256", "持续受火"]:
            self.assertIn(feature, latest)

    def test_prison_special_and_touch_notes(self):
        latest = BODY[:BODY.index("【v0.46 · 新增】")]
        for feature in ["灭火瓶耗尽", "猎杀者突击", "蜘蛛首领", "关闭机关碰撞", "手机切后台"]:
            self.assertIn(feature, latest)

    def test_release_notes_are_player_facing(self):
        latest = BODY[:BODY.index("【v0.46 · 新增】")]
        for word in ["tres", "RPC", "Host", "NetworkWorld", "checks=", "测试通过", "导出字段"]:
            self.assertNotIn(word, latest)


if __name__ == "__main__":
    unittest.main()
