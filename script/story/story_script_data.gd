

## ── 架构定位 ──
## 系统：自定义剧情 ｜ 层：数据（RefCounted，纯静态）
## 职责：存「可触发剧情」的台词表 —— 与安全屋台词同构（固定 NPC 页 + 按角色分支）。
## 依赖：无
## 被调用：script/story/story_sequence.gd
##
## 【数据结构】
## ```
## "key": {
##     "npc_name": "多啦A梦",              # 固定角色名（显示用）
##     "common":  [页面, ...],             # 开场固定页（所有人一样）
##     "by_character": { "<日文角色名>": [页面, ...] },   # 该角色的分支页
##     "fallback": [页面, ...],            # 角色没有专属分支时用（可空）
##     "closing": [页面, ...],             # 收尾固定页
## }
## 页面 = { "speaker": "说话人", "lines": ["第一句", "第二句"], "portrait": null }
## ```
## 角色名用 **日文原名**（`CharacterData.character_name`，如 `のび太` / `ジャイアン`），
## 与 `Global.CHARACTER_NAME_ZH` 的键一致 —— 这样数据表不依赖角色 id / 资源路径。
##
## 【本表内容来源】
## `map0030_doraemon_*` 来自原作 Map0030「扉」事件（死亡岛第三关 · 多啦A梦剧情），
## 原作实际事件 ID=65、名字「扉」、坐标 (11,9)、第 2 页的 0x34 命令块；
## 本作节点虽叫 E0066，位置 (368,304) 正好对应同一事件，不按节点后缀猜原作编号。
## 按连续的初次见面与铜锣烧委托拆成两段；原作两段在同一次事件中连播。
## 11550 あたり1 [100,50,50] → 音量 0dB / 音高 0.5 / 居中，11410 [5,0] → 等待 0.5 秒。
## 尾部 11550 ドア開け4 [100,100,50]；自言自语只在变量随机 1..3 等于 1 时出现。

## ⚠ `STORY_DATA_BEGIN/END` 之间由「剧情编辑器」（scene/story_editor.tscn，
## 根目录 `打开剧情编辑器.cmd`）自动重写：内容必须是**合法 GDScript 字典字面量**，
## 且只含字符串 / 数字 / 布尔 / null / 数组 / 字典。手改也可以，保持 JSON 风格最稳。
# ==== STORY_DATA_BEGIN ====
const SCRIPTS: Dictionary = {
	"map0030_doraemon_meet": {
		"npc_name": "多啦A梦",
		"entries": [
			{
				"type": "sound",
				"path": "res://sound/あたり1.ogg",
				"volume_db": 0.0,
				"pitch": 0.5,
				"pan": 0.5
			},
			{
				"type": "wait",
				"seconds": 0.5
			},
			{
				"type": "page",
				"speaker": "多啦A梦",
				"portrait": "res://art/Face/主人公顔.png",
				"portrait_index": 2,
				"lines": [
					"啊、你好。",
					"我是多啦A梦。"
				]
			},
			{
				"type": "character",
				"character": "のび太",
				"entries": [
					{
						"type": "page",
						"speaker": "大雄",
						"portrait": "res://art/Face/主人公顔.png",
						"portrait_index": 9,
						"lines": [
							"多啦A梦！？",
							"终于找到你了！"
						]
					},
					{
						"type": "page",
						"speaker": "多啦A梦",
						"portrait": "res://art/Face/主人公顔.png",
						"portrait_index": 11,
						"lines": [
							"嗯？　其他的机体么？",
							"我们是量产型的、所以脸的类型很少。"
						]
					},
					{
						"type": "page",
						"speaker": "大雄",
						"portrait": "res://art/Face/主人公顔.png",
						"portrait_index": 12,
						"lines": [
							"是这样啊……。"
						]
					}
				]
			},
			{
				"type": "character",
				"character": "ジャイアン",
				"entries": [
					{
						"type": "page",
						"speaker": "胖虎",
						"portrait": "res://art/Face/主人公顔.png",
						"portrait_index": 8,
						"lines": [
							"哎、是多啦A梦啊！"
						]
					},
					{
						"type": "page",
						"speaker": "多啦A梦",
						"portrait": "res://art/Face/主人公顔.png",
						"portrait_index": 11,
						"lines": [
							"嗯？　其他的机体么？",
							"我们是量产型的、所以脸的类型很少。"
						]
					},
					{
						"type": "page",
						"speaker": "胖虎",
						"portrait": "res://art/Face/主人公顔.png",
						"portrait_index": 8,
						"lines": [
							"啊、可恶。原来是亲戚啊。"
						]
					}
				]
			},
			{
				"type": "character",
				"character": "スネ夫",
				"entries": [
					{
						"type": "page",
						"speaker": "小夫",
						"portrait": "res://art/Face/主人公顔.png",
						"portrait_index": 4,
						"lines": [
							"多啦A梦！？",
							"终于找到你了！"
						]
					},
					{
						"type": "page",
						"speaker": "多啦A梦",
						"portrait": "res://art/Face/主人公顔.png",
						"portrait_index": 11,
						"lines": [
							"嗯？　其他的机体么？",
							"我们是量产型的、所以脸的类型很少。"
						]
					},
					{
						"type": "page",
						"speaker": "小夫",
						"portrait": "res://art/Face/主人公顔.png",
						"portrait_index": 6,
						"lines": [
							"啊啊、说起来多啦A梦",
							"还真的是量产型的么……？"
						]
					}
				]
			},
			{
				"type": "character",
				"character": "しずか",
				"entries": [
					{
						"type": "page",
						"speaker": "静香",
						"portrait": "res://art/Face/主人公顔k.png",
						"portrait_index": 1,
						"lines": [
							"多啦A梦！",
							"原来你平安无事啊！"
						]
					},
					{
						"type": "page",
						"speaker": "多啦A梦",
						"portrait": "res://art/Face/主人公顔.png",
						"portrait_index": 11,
						"lines": [
							"嗯？　其他的机体么？",
							"我们是量产型的、所以脸的类型很少。"
						]
					},
					{
						"type": "page",
						"speaker": "静香",
						"portrait": "res://art/Face/主人公顔k.png",
						"portrait_index": 2,
						"lines": [
							"啊……对不起。"
						]
					}
				]
			},
			{
				"type": "character",
				"character": "出木杉",
				"entries": [
					{
						"type": "page",
						"speaker": "出木杉",
						"portrait": "res://art/Face/神成さん他.png",
						"portrait_index": 3,
						"lines": [
							"是多啦A梦啊！",
							"原来你平安无事啊！"
						]
					},
					{
						"type": "page",
						"speaker": "多啦A梦",
						"portrait": "res://art/Face/主人公顔.png",
						"portrait_index": 11,
						"lines": [
							"嗯？　其他的机体么？",
							"我们是量产型的、所以脸的类型很少。"
						]
					},
					{
						"type": "page",
						"speaker": "出木杉",
						"portrait": "res://art/Face/神成さん他.png",
						"portrait_index": 6,
						"lines": [
							"别的多啦A梦么。",
							"对不起。"
						]
					}
				]
			},
			{
				"type": "character",
				"character": "安雄",
				"entries": [
					{
						"type": "page",
						"speaker": "安雄",
						"portrait": "res://art/Face/現代元.png",
						"portrait_index": 4,
						"lines": [
							"是多啦A梦啊！",
							"原来你平安无事啊！"
						]
					},
					{
						"type": "page",
						"speaker": "多啦A梦",
						"portrait": "res://art/Face/主人公顔.png",
						"portrait_index": 11,
						"lines": [
							"嗯？　其他的机体么？",
							"我们是量产型的、所以脸的类型很少。"
						]
					},
					{
						"type": "page",
						"speaker": "安雄",
						"portrait": "res://art/Face/現代元.png",
						"portrait_index": 4,
						"lines": [
							"啊、是这样啊。不好意思。"
						]
					}
				]
			},
			{
				"type": "character",
				"character": "聖奈",
				"entries": [
					{
						"type": "page",
						"speaker": "圣奈",
						"portrait": "res://art/Face/現代元.png",
						"portrait_index": 13,
						"lines": [
							"??? 啊、狸猫化生的妖怪…"
						]
					},
					{
						"type": "page",
						"speaker": "多啦A梦",
						"portrait": "res://art/Face/主人公顔.png",
						"portrait_index": 2,
						"lines": [
							"我可不是狸猫啊。"
						]
					},
					{
						"type": "page",
						"speaker": "圣奈",
						"portrait": "res://art/Face/現代元.png",
						"portrait_index": 0,
						"lines": [
							"…………。"
						]
					}
				]
			}
		]
	},
	"map0030_doraemon_quest": {
		"npc_name": "多啦A梦",
		"entries": [
			{
				"type": "page",
				"speaker": "多啦A梦",
				"portrait": "res://art/Face/主人公顔.png",
				"portrait_index": 2,
				"lines": [
					"我现在、在一个很安全的设施里",
					"有足够的食物。"
				]
			},
			{
				"type": "page",
				"speaker": "多啦A梦",
				"portrait": "res://art/Face/主人公顔.png",
				"portrait_index": 2,
				"lines": [
					"只是、在躲进设施的时候很慌张",
					"忘记去拿铜锣烧了。"
				]
			},
			{
				"type": "page",
				"speaker": "多啦A梦",
				"portrait": "res://art/Face/主人公顔.png",
				"portrait_index": 2,
				"lines": [
					"于是，我的提议是这样的。",
					"你们如果把铜锣烧给我带来的话",
					"我就帮你们把通向港口的门给打开。"
				]
			},
			{
				"type": "character",
				"character": "のび太",
				"entries": [
					{
						"type": "page",
						"speaker": "大雄",
						"portrait": "res://art/Face/主人公顔.png",
						"portrait_index": 0,
						"lines": [
							"真的？"
						]
					}
				]
			},
			{
				"type": "character",
				"character": "ジャイアン",
				"entries": [
					{
						"type": "page",
						"speaker": "胖虎",
						"portrait": "res://art/Face/主人公顔.png",
						"portrait_index": 10,
						"lines": [
							"真的么？",
							"欺骗我的话、就在这里了结你。"
						]
					}
				]
			},
			{
				"type": "character",
				"character": "スネ夫",
				"entries": [
					{
						"type": "page",
						"speaker": "小夫",
						"portrait": "res://art/Face/主人公顔.png",
						"portrait_index": 6,
						"lines": [
							"难道说、是因为你在",
							"这里工作的原因？"
						]
					}
				]
			},
			{
				"type": "character",
				"character": "しずか",
				"entries": [
					{
						"type": "page",
						"speaker": "静香",
						"portrait": "res://art/Face/主人公顔k.png",
						"portrait_index": 0,
						"lines": [
							"可以相信你么？"
						]
					}
				]
			},
			{
				"type": "character",
				"character": "出木杉",
				"entries": [
					{
						"type": "page",
						"speaker": "出木杉",
						"portrait": "res://art/Face/神成さん他.png",
						"portrait_index": 6,
						"lines": [
							"听起来让人很高兴啊、",
							"但是，真的可以相信么？"
						]
					}
				]
			},
			{
				"type": "character",
				"character": "咲夜",
				"entries": [
					{
						"type": "page",
						"speaker": "咲夜",
						"portrait": "res://art/Face/主人公顔2.png",
						"portrait_index": 0,
						"lines": [
							"相当慷慨大方啊。",
							"不是在骗我们？"
						]
					}
				]
			},
			{
				"type": "character",
				"character": "健治",
				"entries": [
					{
						"type": "page",
						"speaker": "健治",
						"portrait": "res://art/Face/現代元.png",
						"portrait_index": 1,
						"lines": [
							"铜锣烧给你之后就给我开启逃生的门",
							"真的么？　真的么？"
						]
					}
				]
			},
			{
				"type": "character",
				"character": "安雄",
				"entries": [
					{
						"type": "page",
						"speaker": "安雄",
						"portrait": "res://art/Face/現代元.png",
						"portrait_index": 4,
						"lines": [
							"咱们现在就去、立刻帮你哪来。",
							"所以这句话不要忘了啊。"
						]
					}
				]
			},
			{
				"type": "character",
				"character": "聖奈",
				"entries": [
					{
						"type": "page",
						"speaker": "圣奈",
						"portrait": "res://art/Face/現代元.png",
						"portrait_index": 0,
						"lines": [
							"这样看起来很方便啊、",
							"不是在说谎吧？"
						]
					}
				]
			},
			{
				"type": "character",
				"character": "サーシャ",
				"entries": [
					{
						"type": "page",
						"speaker": "萨夏",
						"portrait": "res://art/Face/サーシャ.png",
						"portrait_index": 3,
						"lines": [
							"开玩笑的要去。",
							"记住你说的报酬啊。"
						]
					}
				]
			},
			{
				"type": "page",
				"speaker": "多啦A梦",
				"portrait": "res://art/Face/主人公顔.png",
				"portrait_index": 2,
				"lines": [
					"脱出手段失去的话会很辛苦啊、",
					"但是关于你们的生存竞争。",
					"想逃出这个岛就好好合作。"
				]
			},
			{
				"type": "random",
				"chance": 0.333333333333333,
				"entries": [
					{
						"type": "page",
						"speaker": "多啦A梦",
						"portrait": "res://art/Face/主人公顔.png",
						"portrait_index": 2,
						"lines": [
							"…………。"
						]
					},
					{
						"type": "page",
						"speaker": "多啦A梦",
						"portrait": "res://art/Face/主人公顔.png",
						"portrait_index": 11,
						"lines": [
							"（这……到底是个怎样的人呢）"
						]
					}
				]
			},
			{
				"type": "sound",
				"path": "res://sound/ドア開け4.ogg",
				"volume_db": 0.0,
				"pitch": 1.0,
				"pan": 0.5
			}
		]
	},
	"map0033_port_escape": {
		"npc_name": "港口升降门撤离演出",
		"entries": [
			{
				"type": "music_stop"
			},
			{
				"color": [
					0.0,
					0.0,
					0.0,
					1.0
				],
				"seconds": 1.0,
				"wait": true,
				"type": "screen_tint"
			},
			{
				"type": "wait",
				"seconds": 1.0
			},
			{
				"type": "sound",
				"path": "res://sound/エレベーター.ogg",
				"pitch": 0.5,
				"volume_db": 0.0
			},
			{
				"type": "tile_replace",
				"target": "UpperLayer",
				"source_id": 0,
				"atlas_cells": [
					[
						0,
						0
					],
					[
						1,
						0
					],
					[
						2,
						0
					]
				]
			},
			{
				"type": "screen_tint",
				"color": [
					1.0,
					1.0,
					1.0,
					1.0
				],
				"seconds": 5.0,
				"wait": true
			},
			{
				"type": "sound",
				"path": "res://sound/ロック解除.ogg",
				"pitch": 1.0,
				"volume_db": 0.0
			},
			{
				"type": "direction",
				"target": "self",
				"direction": 2
			},
			{
				"type": "wait",
				"seconds": 0.5
			},
			{
				"type": "sound",
				"path": "res://sound/ドア開け3.ogg",
				"pitch": 1.0,
				"volume_db": 0.0
			},
			{
				"type": "direction",
				"target": "self",
				"direction": 3
			},
			{
				"type": "wait",
				"seconds": 0.1
			},
			{
				"type": "direction",
				"target": "self",
				"direction": 1
			},
			{
				"type": "wait",
				"seconds": 0.2
			}
		]
	},
	"map0031_doraemon_ask": {
		"npc_name": "多啦A梦",
		"entries": [
			{
				"type": "page",
				"speaker": "多啦A梦",
				"portrait": "res://art/Face/主人公顔.png",
				"portrait_index": 2,
				"lines": [
					"把铜锣烧的盒子拿来吧。",
					"我想是忘在里面仓库了。"
				]
			}
		]
	},
	"map0031_doraemon_give": {
		"npc_name": "多啦A梦",
		"entries": [
			{
				"type": "sound",
				"path": "res://sound/カチャ.ogg"
			},
			{
				"type": "page",
				"speaker": "多啦A梦",
				"portrait": "res://art/Face/主人公顔.png",
				"portrait_index": 2,
				"lines": [
					"从那个缝隙递进来！"
				]
			},
			{
				"type": "page",
				"speaker": "多啦A梦",
				"portrait": "res://art/Face/主人公顔.png",
				"portrait_index": 2,
				"lines": [
					"喏，这是通往东边安全屋的钥匙！"
				]
			}
		]
	},
	"map0031_warehouse_door": {
		"npc_name": "我",
		"entries": [
			{
				"type": "page",
				"speaker": "我",
				"lines": [
					"铜锣烧的盒子好像就在这后面。",
					"贴着「防犯装置作动中」的告示……"
				]
			}
		]
	},
	"map0031_sealed_door": {
		"npc_name": "我",
		"entries": [
			{
				"type": "page",
				"speaker": "我",
				"lines": [
					"这扇门被锁住了。"
				]
			},
			{
				"type": "page",
				"speaker": "我",
				"lines": [
					"（用从多啦A梦那里拿到的钥匙打开了锁）"
				]
			},
			{
				"type": "sound",
				"path": "res://sound/カギ開け.ogg"
			},
			{
				"type": "page",
				"speaker": "我",
				"lines": [
					"……开了。"
				]
			}
		]
	},
	"map0031_sealed_door_locked": {
		"npc_name": "我",
		"entries": [
			{
				"type": "page",
				"speaker": "我",
				"lines": [
					"门被牢牢锁住了。",
					"好像需要一把钥匙。"
				]
			}
		]
	}
}
# ==== STORY_DATA_END ====


## 该 key 是否存在。
static func has_script(key: String) -> bool:
	return SCRIPTS.has(key)


## 拼出一轮完整页面：common → 角色分支（或 fallback）→ closing。
## `character_name` 用 **日文原名**（`CharacterData.character_name`）。
## 取不到专属分支时用 fallback；fallback 也为空就只出 common + closing。
## 新格式（entries）与旧格式都支持，统一走 `compile()`。
static func pages_for(key: String, character_name: String) -> Array:
	var pages: Array = compile(key, character_name).get("pages", [])
	return pages


## 编译一段剧情为「页面 + 音效 cues」。
## 返回值：
##   pages: Array[Dictionary]，每页 {speaker, lines, portrait}
##   cues : Array，长度 = pages.size()+1
##          cues[i] = 显示第 i 页**之前**要播的音效步骤；
##          cues[pages.size()] = 全部页面播完后的尾部音效。
##
## 【entries 步骤类型】（剧情编辑器可视化编辑，按顺序执行）
##   {"type":"page", "speaker":..., "lines":[...], "portrait":...}
##   {"type":"sound", "path":"res://sound/xxx.ogg", "volume_db":0.0, "pitch":1.0}
##   {"type":"character", "character":"のび太", "entries":[...]}   # 当前角色匹配才展开
##   {"type":"fallback", "entries":[...]}                          # 没有任何 character 命中时展开
static func compile(key: String, character_name: String) -> Dictionary:
	if not has_script(key):
		return {"pages": [], "cues": []}
	var data: Dictionary = SCRIPTS[key]
	## 正式资源使用「ジャイ」「静香」，原作表使用「ジャイアン」「しずか」。
	## 只统一查询键，保留作者的数据键与页面显示名，避免正式角色误走 fallback。
	var aliases: Dictionary = {"ジャイ": "ジャイアン", "静香": "しずか"}
	var branch_name: String = str(aliases.get(character_name, character_name))
	var raw_entries: Variant = data.get("entries")
	if raw_entries is Array:
		return _compile_entries(raw_entries as Array, branch_name)
	return _compile_legacy(data, branch_name)


## 演出步骤：角色条件展开后保留完整顺序，可含无对白的音效/等待/图块/色调演出。
## compile() 仍提供旧pages/cues接口，旧调用方行为不变。
static func playback_steps_for(key: String, character_name: String) -> Array:
	if not has_script(key):
		return []
	var data: Dictionary = SCRIPTS[key]
	var raw: Variant = data.get("entries")
	if not (raw is Array):
		var steps: Array = []
		for page: Dictionary in pages_for(key, character_name):
			var copy: Dictionary = page.duplicate(true)
			copy["type"] = "page"
			steps.append(copy)
		return steps
	var aliases: Dictionary = {"ジャイ": "ジャイアン", "静香": "しずか"}
	var out: Array = []
	_flatten_playback(raw, str(aliases.get(character_name, character_name)), out)
	return out


static func _flatten_playback(entries: Array, character_name: String, out: Array) -> void:
	var matched: bool = false
	for value: Variant in entries:
		if value is Dictionary and str(value.get("type", "")) == "character" and str(value.get("character", "")) == character_name:
			matched = true
	for value: Variant in entries:
		if not (value is Dictionary):
			continue
		var step: Dictionary = value
		var type: String = str(step.get("type", "page"))
		if type == "character" or type == "fallback" or type == "random":
			if (type == "character" and str(step.get("character", "")) == character_name) or (type == "fallback" and not matched) or (type == "random" and randf() < float(step.get("chance", 0.0))):
				var child: Variant = step.get("entries", [])
				if child is Array:
					_flatten_playback(child, character_name, out)
		else:
			out.append(step.duplicate(true))


## 多段连播：pages 顺序拼接；cues 在段边界合并（上一段尾部 + 下一段开头是同一时刻）。
static func compile_many(keys: Array, character_name: String) -> Dictionary:
	var pages: Array[Dictionary] = []
	var cues: Array = []
	for key_value: Variant in keys:
		var part: Dictionary = compile(str(key_value), character_name)
		var part_pages: Array = part.get("pages", [])
		if part_pages.is_empty():
			continue
		var part_cues: Array = part.get("cues", [])
		if cues.is_empty():
			for one: Variant in part_cues:
				cues.append(one)
		else:
			var joined: Array = (cues[cues.size() - 1] as Array).duplicate()
			for one: Variant in (part_cues[0] as Array):
				joined.append(one)
			cues[cues.size() - 1] = joined
			for i: int in range(1, part_cues.size()):
				cues.append(part_cues[i])
		for page: Variant in part_pages:
			pages.append(page)
	return {"pages": pages, "cues": cues}


static func _compile_entries(entries: Array, character_name: String) -> Dictionary:
	## 先判断有没有角色命中：fallback 只在**没有任何** character 命中时展开。
	var matched: bool = false
	for entry_value: Variant in entries:
		if entry_value is Dictionary:
			var entry: Dictionary = entry_value
			if str(entry.get("type", "")) == "character" \
					and str(entry.get("character", "")) == character_name:
				matched = true
				break
	var pages: Array[Dictionary] = []
	var cues: Array = [[]]
	var pending: Array = []
	_expand(entries, character_name, matched, pages, cues, pending)
	var tail: Array = (cues[cues.size() - 1] as Array).duplicate()
	for one: Variant in pending:
		tail.append(one)
	cues[cues.size() - 1] = tail
	return {"pages": pages, "cues": cues}


static func _expand(entries: Array, character_name: String, character_matched: bool,
		pages: Array[Dictionary], cues: Array, pending: Array) -> void:
	for entry_value: Variant in entries:
		if not (entry_value is Dictionary):
			continue
		var entry: Dictionary = entry_value
		match str(entry.get("type", "page")):
			"page":
				var page: Dictionary = _page_of(entry)
				if page.is_empty():
					continue
				var before: Array = (cues[cues.size() - 1] as Array).duplicate()
				for one: Variant in pending:
					before.append(one)
				cues[cues.size() - 1] = before
				pending.clear()
				pages.append(page)
				cues.append([])
			"sound":
				if not str(entry.get("path", "")).is_empty():
					pending.append(entry)
			"character":
				if str(entry.get("character", "")) == character_name:
					var sub: Variant = entry.get("entries", [])
					if sub is Array:
						_expand(sub as Array, character_name, character_matched, pages, cues, pending)
			"fallback":
				if not character_matched:
					var sub: Variant = entry.get("entries", [])
					if sub is Array:
						_expand(sub as Array, character_name, character_matched, pages, cues, pending)
			"random":
				if randf() < float(entry.get("chance", 0.0)):
					var sub: Variant = entry.get("entries", [])
					if sub is Array:
						_expand(sub as Array, character_name, character_matched, pages, cues, pending)


static func _page_of(step: Dictionary) -> Dictionary:
	var lines: Array = []
	var raw: Variant = step.get("lines", [])
	if raw is Array:
		for line: Variant in (raw as Array):
			var s: String = str(line).strip_edges()
			if not s.is_empty():
				lines.append(s)
	else:
		var one: String = str(raw).strip_edges()
		if not one.is_empty():
			lines.append(one)
	if lines.is_empty():
		return {}
	var page: Dictionary = {"speaker": str(step.get("speaker", "")), "lines": lines}
	page["portrait"] = step.get("portrait")
	for field: String in ["portrait_index", "portrait_grid_cols", "portrait_grid_rows"]:
		if step.has(field):
			page[field] = step[field]
	return page


## 编辑器保存路径与网格参数；统一复用 CharacterData.portrait_texture() 裁出单张头像。
## 旧数据仅有路径且不带格号时仍显示整图，已是 Texture2D 的页面保持不变。
static func resolve_portrait(page: Dictionary) -> Texture2D:
	var value: Variant = page.get("portrait")
	if value is Texture2D:
		return value as Texture2D
	if not (value is String) or str(value).is_empty() or not ResourceLoader.exists(str(value)):
		return null
	var texture: Texture2D = load(str(value)) as Texture2D
	if texture == null or not page.has("portrait_index"):
		return texture
	var face := CharacterData.new()
	face.portrait = texture
	face.portrait_index = int(page.get("portrait_index", 0))
	face.portrait_grid_cols = maxi(1, int(page.get("portrait_grid_cols", 4)))
	face.portrait_grid_rows = maxi(1, int(page.get("portrait_grid_rows", 4)))
	return face.portrait_texture()


## 旧格式：common → by_character[角色]（否则 fallback）→ closing；无音效 cues。
static func _compile_legacy(data: Dictionary, character_name: String) -> Dictionary:
	var pages: Array[Dictionary] = []
	var common: Variant = data.get("common", [])
	if common is Array:
		for page_value: Variant in (common as Array):
			if page_value is Dictionary:
				var page: Dictionary = _page_of(page_value)
				if not page.is_empty():
					pages.append(page)
	var by_char: Dictionary = {}
	if data.get("by_character") is Dictionary:
		by_char = data["by_character"] as Dictionary
	var branch: Variant = by_char.get(character_name, [])
	if not (branch is Array) or (branch as Array).is_empty():
		branch = data.get("fallback", [])
	if branch is Array:
		for page_value: Variant in (branch as Array):
			if page_value is Dictionary:
				var page: Dictionary = _page_of(page_value)
				if not page.is_empty():
					pages.append(page)
	var closing: Variant = data.get("closing", [])
	if closing is Array:
		for page_value: Variant in (closing as Array):
			if page_value is Dictionary:
				var page: Dictionary = _page_of(page_value)
				if not page.is_empty():
					pages.append(page)
	var cues: Array = []
	for _i: int in pages.size() + 1:
		cues.append([])
	return {"pages": pages, "cues": cues}


## 固定 NPC 名（仅用于调试日志；页面里的 speaker 已逐条写好）。
static func npc_name(key: String) -> String:
	if not has_script(key):
		return ""
	return str(SCRIPTS[key].get("npc_name", ""))


## 该 key 覆盖了哪些角色的专属分支（供 UI / 文档展示）。
static func character_names(key: String) -> Array[String]:
	var out: Array[String] = []
	if not has_script(key):
		return out
	var by_char: Dictionary = SCRIPTS[key].get("by_character", {})
	for name: Variant in by_char.keys():
		out.append(str(name))
	var entries: Variant = SCRIPTS[key].get("entries", [])
	if entries is Array:
		for entry: Variant in entries:
			if entry is Dictionary and str(entry.get("type", "")) == "character":
				var branch: String = str(entry.get("character", ""))
				if not branch.is_empty() and not out.has(branch):
					out.append(branch)
	out.sort()
	return out
