"""安全屋编辑器离线结构回归；不启动 Godot，不修改项目文件。"""
import ast
import json
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
DATA_PATH = ROOT / "script/safehouse_dialogue_data.gd"
BINDINGS_PATH = ROOT / "script/safehouse_dialogue_bindings.gd"


def read(path):
    return path.read_text(encoding="utf-8")


def gd_literal(source, declaration, end_marker):
    block = source.split(declaration, 1)[1].split(end_marker, 1)[0]
    block = re.sub(r"(?m)^\s*##.*$", "", block).strip()
    return ast.literal_eval(block)


class SafehouseStoryEditorStaticCheck(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.source = read(DATA_PATH)
        cls.dialogues = gd_literal(cls.source, "const DIALOGUES: Dictionary =", "# ==== SAFEHOUSE_DATA_END ====")
        cls.bindings_source = read(BINDINGS_PATH)
        cls.bindings = gd_literal(cls.bindings_source, "const MAP_BINDINGS: Dictionary =", "# ==== SAFEHOUSE_BINDINGS_END ====")
        cls.store = read(ROOT / "script/tools/safehouse_story_store.gd")
        cls.editor = read(ROOT / "script/tools/safehouse_story_editor.gd")

    def test_original_dialogue_inventory(self):
        self.assertEqual(set(self.dialogues), {
            "ch1_start", "ch1_end", "ch2_end", "ch3_end", "night1_start", "night1_end",
            "night2_end", "night3_end", "death1_start", "death1_end", "death2_end", "death3_end",
        })
        for key, entry in self.dialogues.items():
            self.assertIn("a", entry, key)
            self.assertIn("b", entry, key)
            for stage in ("a", "b", "c"):
                for character, lines in entry.get(stage, {}).items():
                    self.assertIsInstance(character, str)
                    self.assertIsInstance(lines, list)
                    self.assertTrue(all(isinstance(line, str) for line in lines))

    def test_first_screen_and_npc_are_preserved(self):
        self.assertEqual(self.dialogues["ch1_start"]["a"]["nobita"], ["大街上全都是怪物", "必须要马上逃脱"])
        self.assertEqual([len(self.dialogues["death3_end"]["npc"][stage]) for stage in ("a", "b", "c")], [1, 4, 1])
        self.assertEqual(len(self.dialogues["death1_start"]["c"]), 10)

    def test_json_roundtrip_keeps_roles_and_batches(self):
        self.assertEqual(json.loads(json.dumps(self.dialogues, ensure_ascii=False)), self.dialogues)

    def test_marked_blocks_are_unique(self):
        for source, label in ((self.source, "DATA"), (self.bindings_source, "BINDINGS")):
            for suffix in ("BEGIN", "END"):
                self.assertEqual(source.count(f"# ==== SAFEHOUSE_{label}_{suffix} ===="), 1)

    def test_production_and_preview_share_binding_resolver(self):
        self.assertIn("return resolve_scene_key(scene_path, BINDINGS.MAP_BINDINGS)", self.source)
        function = self.source.split("static func resolve_scene_key", 1)[1].split("static func automatic_key_for_scene", 1)[0]
        self.assertLess(function.index("if overrides.has(path)"), function.index("return automatic_key_for_scene(path)"))
        self.assertIn("DATA.resolve_scene_key(path, _bindings)", self.editor)
        for key in self.bindings.values():
            self.assertTrue(key == "" or key in self.dialogues)

    def test_existing_speaker_and_read_state_flow_remains(self):
        self.assertIn("var bucket: Array[String] = fresh if not fresh.is_empty() else fallback", self.source)
        game_init = read(ROOT / "script/game_init.gd")
        for token in ("SAFEHOUSE_DIALOGUE_DATA.key_for_scene", "Global.has_seen_safehouse_dialogue(key)",
                      "Global.mark_safehouse_dialogue_seen(key)", "cd.portrait_texture()", 'net.rpc("sync_safehouse_dialogue"'):
            self.assertIn(token, game_init)

    def test_storage_rejects_unsafe_paths_and_conflicts(self):
        for token in ("path != DATA_PATH and path != BINDINGS_PATH", "read_text(path) != expected",
                      "source.count(begin) != 1", 'JSON.stringify(parsed, "", true) != JSON.stringify(value, "", true)', "validate_dialogues(value)",
                      "validate_bindings(value, dialogues)", "FileAccess.file_exists(temporary)"):
            self.assertIn(token, self.store)
        self.assertNotIn("ResourceSaver.save", self.store + self.editor)
        self.assertNotIn("ConfigFile.new", self.store + self.editor)
        self.assertNotIn("save_to_slot", self.store + self.editor)

    def test_main_editor_only_routes_saving_to_active_mode(self):
        main = read(ROOT / "script/tools/story_editor.gd")
        self.assertIn('"安全屋台词 / 地图绑定", _open_safehouse_editor', main)
        self.assertIn('_safehouse_editor.call("save_current")', main)
        self.assertIn('if _safehouse_editor != null and _safehouse_editor.visible:', main)


if __name__ == "__main__":
    unittest.main(verbosity=2)
