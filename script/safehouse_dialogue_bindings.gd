extends RefCounted

## 精确地图路径覆盖表。未列出的地图继续使用 safehouse_dialogue_data.SCENE_KEYS。
## 空字符串表示明确禁用该地图的自动台词；删除条目表示恢复自动识别。
## 由剧情编辑器写入，运行时与编辑器共用此表，不改写作者地图。
# ==== SAFEHOUSE_BINDINGS_BEGIN ====
const MAP_BINDINGS: Dictionary = {}
# ==== SAFEHOUSE_BINDINGS_END ====
