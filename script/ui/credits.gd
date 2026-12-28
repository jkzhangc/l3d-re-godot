extends CanvasLayer
const Pointer := preload("res://script/ui/menu_pointer.gd")

## ── 架构定位 ──
## 系统：制作人名单（ED）｜ 层：UI（CanvasLayer 95，独立场景，change_scene 进入）
## 联机：纯本地表现（由 CampaignEnding 经 request_scene_change 把所有端带进来）。
## 职责：黑底 + 名单文字自下而上滚动（L4D2 式），l3d_ed.mp3；滚完或按确定/取消/菜单键 → 标题。
## 2026-09-14 改版：
##   · 名单文本整体中文化（原作为日文；译文为本项目自译，可在 Inspector 改 credits_text）。
##   · 原「[もっとも演技のよかったキャスト]」角色平铺段移除，替换为 L4D2 式
##     「幸存者战报」排名段（击杀/爆头/受伤/死亡最多 + 最终生死状态），
##     数据取 ChapterStats 战役累计（跨章节），运行时填入 @@STATS@@ 占位行。
##   · BGM 接管：CampaignEnding 的 ED BGM 从对话段连续压进来（单机/Host）。
##     ★2026-09-27 收敛：交接裁决统一走 `CampaignEnding.take_over_ending_music()` ——
##     由 ED 节点自己回答"这份 BGM 还能不能继续用"，返回 false（找不到实例 / 实例连播放器
##     都没有）时本场景才自播 l3d_ed.mp3。避免"两处各判一次、判假就多起一份"的双 BGM。
## CanvasLayer 95：压过终章黑幕（90，进本场景后仍由 CampaignEnding 持有 BGM）与世界（0）。

const TITLE_SCENE := "res://scene/title_screen.tscn"
const ED_MUSIC_PATH := "res://music/l3d_ed.mp3"
const SKIP_ACTIONS: Array[String] = ["确定键", "取消键", "菜单键"]
## 战报占位行：credits_text 里出现该行 → 运行时替换为排名段（无数据时替换为空）
const STATS_PLACEHOLDER := "@@STATS@@"

## 名单文本（可在 Inspector 编辑；默认 = 原作名单全文中译 + 本项目段占位）
@export_multiline var credits_text: String = """@@STATS@@

　　　　　野比大雄的生化危机 〜LEFT 3 DEAD〜


　　[原作]
　　藤子·F·不二雄（哆啦A梦）
　　aaa 等（野比大雄的生化危机）

　　[导演]
　　正宗金田

　　[助理导演]
　　ティンダロス

　　[NG镜头最多的卡司]
　　布蕾尔女士以 1/5 的概率乱入香艳镜头

　　[贡献香艳镜头最多的卡司]
　　布蕾尔女巫

　　[最敬业的僵尸卡司]
　　僵尸A
　　僵尸B
　　3号酱
　　僵尸D
　　僵尸E
　　僵尸F
　　僵尸G

　　[最有猎人风范的卡司]
　　猎人α
　　猎人β
　　猎人γ
　　奇美拉

　　[最不受女性待见的虫子卡司]
　　脑螨虫
　　黑虎

　　[最具职业精神的Boss卡司]
　　暴君
　　复仇女神
　　生物巨兽
　　ティンダロス

　　[程序]
　　红锹甲

　　[战役剪辑]
　　诗织

　　[特别鸣谢]
　　野比ハザCODE:Vow制作团队
　　冲绳

　　―――

　　野比大雄的求生之路 〜L3D 重制版〜

　　[重制]
　　野比ハザ重制组（Godot 4）
　　制作：剑客
　　策划/玩法设计：Eluniht、阿茶Atea、剑客
　　测试：Eluniht、阿茶Atea、乔杉杉、划水员、小石曼曼、丧尸洗头用飘柔、
　　　　　肥熊指挥官、关卡设置、11不会玩、无辜杰克
　　特别感谢：Eluniht、阿茶Atea、乔杉杉、划水员、小石曼曼、丧尸洗头用飘柔、
　　　　　　　肥熊指挥官、关卡设置、11不会玩、无辜杰克、加速赔冰、还有 你

　　 感谢游玩！
　　　　在本片拍摄中牺牲的
　　　　　僵尸等的数量　……　众多"""

@export_range(10.0, 300.0, 5.0) var scroll_speed: float = 40.0  ## 上滚速度（px/s）

var _label: Label
var _music: AudioStreamPlayer
var _external_ending: CampaignEnding = null  ## 承接 CampaignEnding 的连续 BGM
var _started: bool = false
var _finished: bool = false
var _armed: bool = false


func _ready() -> void:
	## ★「通关时长」定格点：ED 段会解除树暂停（`CampaignEnding._go_credits`，名单要靠
	## `_process` 滚动），如果不停表，看名单的时长会被算进通关时间。
	var clock_holder: Node = get_node_or_null("/root/ChapterStats")
	if clock_holder != null and clock_holder.has_method("stop_campaign_clock"):
		clock_holder.call("stop_campaign_clock")
	## 竞速 / 总统计结算（2026-11-10）：ED = 本局通关。停表之后再读，拿到的就是定格值。
	var g_node: Node = get_node_or_null("/root/Global")
	if g_node != null and g_node.has_method("finish_run"):
		g_node.call("finish_run", true)

	var black: ColorRect = ColorRect.new()
	black.color = Color.BLACK
	black.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(black)

	_label = Label.new()
	_label.text = credits_text.replace(STATS_PLACEHOLDER, _build_stats_block())
	# 字体/阴影走全局（ark-pixel 固定色规范）
	var g: Node = get_node_or_null("/root/Global")
	if g and g.has_method("get_text_font"):
		_label.add_theme_font_override("font", g.get_text_font(24))
		_label.add_theme_font_size_override("font_size", 24)
	if g and g.has_method("apply_text_shadow"):
		g.apply_text_shadow(_label)
	_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	add_child(_label)
	# 布局：先强制排版拿到高度，再放到屏幕底部
	# （CanvasLayer 不是 CanvasItem，没有 get_viewport_rect()——走 viewport 实例取）
	_label.reset_size()
	var vp_size: Vector2 = get_viewport().get_visible_rect().size
	_label.position = Vector2(0.0, vp_size.y)
	_fit_label_width(vp_size.x)

	## ★联机同步（2026-09-27）：客户端本地没有全队战役统计（击杀只在 Host 上累计）→
	## `@@STATS@@` 段要么整段空白、要么与主机不同（用户实测"客户端跟主机内容好像不一样"）。
	## 先按本地渲染，再向 Host 拉一次权威文本，到达后**原地重排**（不动滚动位置，
	## 避免"正在看名单的人从头重看"）。
	var stats_node: Node = get_node_or_null("/root/ChapterStats")
	if stats_node:
		if stats_node.has_signal("remote_stats_applied") \
				and not stats_node.remote_stats_applied.is_connected(_refresh_text_from_remote):
			stats_node.connect("remote_stats_applied", _refresh_text_from_remote)
		if stats_node.has_method("request_sync_from_host"):
			stats_node.call("request_sync_from_host")

	# ED 音乐：优先接 CampaignEnding 的连续 BGM（对话段已在播）；没有才自播。
	## ★2026-09-27：交接判定**收敛到 CampaignEnding.take_over_ending_music()** —— 由它裁决
	## "这份 BGM 能不能继续用"，返回 false 才允许本场景自播。旧写法是这里自己读
	## is_ending_music_playing()，判据一旦为假就会**同时存在两份 l3d_ed**
	##（用户实测「进入制作人员名单时 ED BGM 又再次播放了」）。
	_external_ending = _find_external_ending()
	if _external_ending != null and not _external_ending.take_over_ending_music():
		_external_ending = null
	if _external_ending == null:
		if ResourceLoader.exists(ED_MUSIC_PATH):
			_music = AudioStreamPlayer.new()
			_music.name = "CreditsMusic"
			_music.stream = load(ED_MUSIC_PATH)
			_music.bus = "Music"
			add_child(_music)
			_music.play()
	print("[Credits] ED_BGM 来源=%s" % (
		"CampaignEnding 接管" if _external_ending != null else "本场景自播"))

	# 0.5s 输入防误触（上一场景的确定键残留）
	var skip := Pointer.action(self, _finish, "跳过")
	skip.hide()
	await get_tree().create_timer(0.5).timeout
	_armed = true
	skip.show()


func _process(delta: float) -> void:
	if _finished:
		return
	_label.position.y -= scroll_speed * delta
	# 滚完（文本底部离开屏幕顶部）→ 结束
	if _label.position.y + _label.size.y < -8.0:
		_finish()


func _unhandled_input(event: InputEvent) -> void:
	if not _armed or _finished:
		return
	for action: String in SKIP_ACTIONS:
		if event.is_action_pressed(action):
			get_viewport().set_input_as_handled()
			_finish()
			return


func _finish() -> void:
	if _finished:
		return
	_finished = true
	if _external_ending and is_instance_valid(_external_ending):
		_external_ending.stop_ending_music()  ## 收连续 BGM 并撤掉它手上的黑幕层
		_external_ending = null
	if _music:
		_music.stop()
	# 回标题：★走统一入口（2026-10-02）——它会清会话状态（座位表 / checkpoint / 任务旗标）。
	# 直连切场景会让「打完一局 → 重新开房」继承上一局的角色与血量（用户实测），
	# 而这里正是"打完一局"的必经之路（ED → 名单 → 回标题）。
	# 仍用 deferred：本函数可能从信号回调里跑，延后一帧再切场景更安全。
	Global.go_to_title_screen.call_deferred()


## ★credits 只是这份 ED BGM 的**临时代管者**：只要本场景被拆掉（正常结束、跳过名单、
## 用调试跳转直接离开……）就必须顺手把 CampaignEnding 一起收掉 —— 否则它会带着那份
## 仍在播放的 l3d_ed 永远挂在 /root 下，下一轮 ED 就变成两份 BGM 叠着响。
func _exit_tree() -> void:
	if _external_ending != null and is_instance_valid(_external_ending):
		_external_ending.stop_ending_music()
	_external_ending = null


## 找外部的终章 ED 节点（CampaignEnding 挂在 /root 下）。
## 优先返回**此刻真在播**的那个实例：上一轮 ED 若因为调试跳转/异常路径没被回收，会留下
## 一个"播放器还在、但已经播完"的实例挂在 /root 下；按"第一个匹配"取就会误判成
## "没有在播" → credits 再自播一份，用户听到的就是 ED BGM 又从头放一遍。
func _find_external_ending() -> CampaignEnding:
	var tree: SceneTree = get_tree()
	if tree == null:
		return null
	var fallback: CampaignEnding = null
	for child: Node in tree.root.get_children():
		var ending: CampaignEnding = child as CampaignEnding
		if ending == null:
			continue
		if ending.is_ending_music_playing():
			return ending
		if fallback == null and ending.has_ending_music():
			fallback = ending
	return fallback


## Host 的权威统计到达 → 用**同一套**占位替换重排文本（滚动位置保持不变）。
func _refresh_text_from_remote() -> void:
	if _finished or _label == null:
		return
	var updated: String = credits_text.replace(STATS_PLACEHOLDER, _build_stats_block())
	if updated == _label.text:
		return
	_label.text = updated
	_label.reset_size()
	var vp_size: Vector2 = get_viewport().get_visible_rect().size
	_fit_label_width(vp_size.x)
	if _label.position.y > vp_size.y - 64.0:
		_label.position.y = vp_size.y   ## 还没滚起来 → 重新贴到底部，保证完整可读
	print("[Credits] 已按 Host 权威统计重排名单内容")


## 把名单 Label 的排版宽度钉在屏幕宽上。
## ★为什么必须有这个函数（2026-11-02 用户实测「名单整体偏右」）：
##   Label 未开 autowrap 时，`minimum_size.x` = **最长一行的宽度**；
##   `size.x = 屏幕宽` 会被 clamp 到这个最小值 —— 一旦某行超宽（例如致谢名单加到 60 字，
##   实测 1608px > 1280），Label 就变成 1653 宽的框，而 `position.x` 仍是 0、
##   文本又是居中绘制 → **整块名单右移 (1653-1280)/2 ≈ 186px**。
##   所以：宽度够就正常铺满；真的超宽时退回自动换行，至少保证水平居中不跑偏。
func _fit_label_width(width: float) -> void:
	_label.size.x = width
	if _label.get_minimum_size().x <= width + 0.5:
		return
	push_warning("[Credits] 有单行超过屏幕宽度（%.0f > %.0f），已改用自动换行" % [
		_label.get_minimum_size().x, width])
	_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_label.size = Vector2(width, _label.get_minimum_size().y)


# ═══════════════════════════════════════
# 幸存者战报（L4D2 式排名段，2026-09-14）
# ═══════════════════════════════════════

func _build_stats_block() -> String:
	## 按战役累计统计生成排名段；无任何战役数据（如编辑器直跑本场景）返回空串。
	var stats_node: Node = get_node_or_null("/root/ChapterStats")
	var players: Node = get_node_or_null("/root/Players")
	if stats_node == null or players == null:
		return ""
	if not stats_node.has_method("get_campaign_totals"):
		return ""
	var total: Dictionary = stats_node.get_campaign_totals()
	if int(total.get("kills", 0)) <= 0:
		return ""  ## 一场都没打过 → 不显示战报

	# 收集每个座位：显示名 + 战役统计
	var g: Node = get_node_or_null("/root/Global")
	var names: Array[String] = []
	var per_seat: Array[Dictionary] = []
	for i: int in players.seat_count():
		var st: PlayerState = players.get_seat(i)
		if st == null or st.character == null:
			continue
		var jp: String = st.character.character_name
		var display: String = jp
		if g and g.get("CHARACTER_NAME_ZH") is Dictionary:
			display = (g.CHARACTER_NAME_ZH as Dictionary).get(jp, jp)
		if display in names:
			continue  ## 双持/重复座位只算一次
		names.append(display)
		per_seat.append({
			"name": display,
			"stats": stats_node.get_campaign_stats_for_seat(i) \
					if stats_node.has_method("get_campaign_stats_for_seat") else {},
			"alive": st.is_alive(),
		})
	if per_seat.is_empty():
		return ""

	var lines: Array[String] = []
	## ★2026-11-01 用户要求：战报放到名单最前面，且「死亡次数 / 通关时长」排在杀敌排名之前。
	lines.append("　　[本次远征]")
	lines.append("　　死亡次数：%d 次" % int(total.get("deaths", 0)))
	var elapsed: float = 0.0
	if stats_node.has_method("get_campaign_elapsed_seconds"):
		elapsed = float(stats_node.call("get_campaign_elapsed_seconds"))
	if elapsed > 0.0:
		lines.append("　　通关时长：%s" % _format_duration(elapsed))
	lines.append("")
	lines.append("　　[幸存者战报]")
	lines.append("")
	## 排名条目：label → 统计键 → 单位（空 = 不带括号数值）
	var rank_defs: Array = [
		["击杀最多的", "kills", " 人"],
		["爆头最多的", "headshots", " 人"],
		["输出伤害最多的", "damage_dealt", ""],
		["承受伤害最多的", "damage_taken", ""],
		["用掉医疗品最多的", "healing_items", " 次"],
		["死了最多次的", "deaths", " 次"],
	]
	for def: Array in rank_defs:
		var best: Dictionary = _pick_top(per_seat, def[1])
		if best.is_empty():
			continue
		if def[1] == "deaths" and int(best.get("value", 0)) <= 0:
			continue  ## 没人死过就不放这一条
		var value_text: String = str(roundi(float(best.get("value", 0)))) + String(def[2])
		lines.append("　　%s：%s（%s）" % [def[0], best.get("name", "?"), value_text])

	## 最终生死状态（L4D2 名单惯例：谁活着走到了终点）
	var survivors: Array[String] = []
	var fallen: Array[String] = []
	for entry: Dictionary in per_seat:
		if bool(entry.get("alive", false)):
			survivors.append(String(entry.get("name", "?")))
		else:
			fallen.append(String(entry.get("name", "?")))
	if not survivors.is_empty():
		lines.append("　　活着走到终点的：%s" % "、".join(survivors))
	if not fallen.is_empty():
		lines.append("　　没能走到终点的：%s" % "、".join(fallen))
	lines.append("")
	return "\n".join(lines)


## 秒 → 「1 小时 23 分」/「23 分 45 秒」/「45 秒」（ED「通关时长」）。
func _format_duration(seconds: float) -> String:
	var s: int = maxi(0, roundi(seconds))
	if s >= 3600:
		return "%d 小时 %d 分" % [s / 3600, (s % 3600) / 60]
	if s >= 60:
		return "%d 分 %d 秒" % [s / 60, s % 60]
	return "%d 秒" % s


func _pick_top(per_seat: Array[Dictionary], key: String) -> Dictionary:
	## 在座位统计里取 key 值最高者。全 0 视为并列（返回空 = 该排名不展示）。
	var best: Dictionary = {}
	var best_value: float = -1.0
	for entry: Dictionary in per_seat:
		var stats: Dictionary = entry.get("stats", {}) as Dictionary
		var value: float = float(stats.get(key, 0.0))
		if value > best_value:
			best_value = value
			best = {"name": entry.get("name", "?"), "value": value}
	if best_value <= 0.0:
		return {}
	return best
