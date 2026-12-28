extends Control
const Pointer := preload("res://script/ui/menu_pointer.gd")

## ── 架构定位 ──
## 标题入口与叠加页。取景层没有游戏会话，也不会启动导演、存档或地图脚本。
const UI := preload("res://script/ui/front_style.gd")
const WORLD := preload("res://script/ui/title_world.gd")
const NAV := preload("res://script/ui/title_navigation.gd")
const SETTINGS := preload("res://script/ui/preferences_menu.gd")
const controls_guide_scene := "res://scene/controls_guide.tscn"
const sfx_cursor_path := "res://sound/タイトルカーソル.WAV"
const sfx_confirm_path := ""
const text_color_index := 1
var _nav: NAV
var _cursor_idx: int:
	get: return _nav.cursor if _nav else 0
var _in_settings := false
var _settings_panel: SETTINGS
var _settings_cursor_idx: int:
	get: return _settings_panel.cursor if is_instance_valid(_settings_panel) else 0
var _world: WORLD
var _toast: Label

func _ready() -> void:
	add_to_group(&"direct_touch_ui")
	var args := OS.get_cmdline_user_args()
	if "--net-test=host" in args or "--net-test=client" in args:
		call_deferred("_go_to_network_lobby")
		return
	$AudioStreamPlayer.bus = "Music"
	UI.panel(self, Vector2.ZERO, UI.INK).z_index = -100
	_world = WORLD.new()
	_world.z_index = -50
	add_child(_world)
	_world.pick_view()
	var shade := TextureRect.new()
	add_child(shade)
	shade.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	shade.mouse_filter = MOUSE_FILTER_IGNORE
	var fade := GradientTexture2D.new()
	fade.gradient = Gradient.new()
	fade.gradient.offsets = PackedFloat32Array([0, 0.23, 0.62, 1])
	fade.gradient.colors = PackedColorArray([Color("080707fc"), Color("070507ed"), Color("0a070bb0"), Color("080509dc")])
	shade.texture = fade
	shade.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	var film := ShaderMaterial.new()
	film.shader = preload("res://script/ui/title_film.gdshader")
	shade.material = film
	_nav = NAV.new()
	add_child(_nav)
	_nav.chosen.connect(_on_chosen)
	var footer := UI.label(_nav, "v%s    /    制作  剑客       l3dre.xyz:8443       QQ 交流群  1125775141" % ProjectSettings.get_setting("application/config/version"), 24, UI.DIM)
	footer.position = Vector2(58, 896)
	var loc := UI.label(_nav, _world.location, 24, UI.DIM)
	loc.set_anchors_and_offsets_preset(PRESET_BOTTOM_RIGHT)
	loc.offset_left = -490
	loc.offset_right = -58
	loc.offset_top = -124
	loc.offset_bottom = -82
	loc.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_toast = UI.label(_nav, "", 24, UI.GOLD)
	_toast.position = Vector2(58, 837)
	_maybe_show_update_log_on_first_launch()

func _blocked() -> bool:
	return _in_settings or _update_log_panel != null or _achievements_overlay != null or _slot_overlay != null or _collection_overlay != null or _records_overlay != null

func _enter_settings(tab := 0) -> void:
	if _in_settings:
		return
	_in_settings = true
	_settings_panel = SETTINGS.new()
	_settings_panel.closed.connect(_exit_settings)
	add_child(_settings_panel)
	if tab != 0:
		_settings_panel._page(tab)

func _exit_settings() -> void:
	_in_settings = false
	if is_instance_valid(_settings_panel):
		_settings_panel.queue_free()
	_settings_panel = null


func _maybe_show_update_log_on_first_launch() -> void:
	if CHANGELOG_VERSION_TEXT.is_empty():
		return
	if Global.changelog_seen_version == CHANGELOG_VERSION_TEXT:
		return
	Global.changelog_seen_version = CHANGELOG_VERSION_TEXT
	Global.save_config()
	## 本帧窗口还在 _ready 里搭，延后一帧再开面板（面板也依赖本帧建好的字体主题）。
	call_deferred("_open_update_log")


## ── F1 更新日志（2026-09-17 用户需求）──
## 菜单「更新日志」和 F1 都可打开更新日志面板（F1/Esc 关闭，确定键展开/收起选中版本）。

const CHANGELOG_VERSION_TEXT := "v0.49（2026-12-28）"
## 更新日志正文字号（12 整数倍铁律）。★折行量宽与建行必须用同一个值（`_wrap_text_to_width`）。
const CHANGELOG_FONT_SIZE: int = 24

## ⚠ CHANGELOG_VERSION_TEXT 是「本版已看过」的判据（`Global.changelog_seen_version`）：
## 改了它 → 玩家下次启动会**自动弹一次**更新日志。所以每次发版必须换新字符串。
const CHANGELOG_BODY := """【v0.49 · 新增】
· 默认使用 16:9 宽屏，想用原来的 4:3 可在「选项 → 画面」切换。手机更改比例后重启生效
· 标题画面会随机展示战役中的街道、学校和港口等地点，丧尸会在场景中游荡
· 点击小海报或按左右键切换模式，点大海报或按确定进入。成就页可以滚动查看解锁进度
· 标题和暂停菜单共用新版选项，可调整窗口分辨率、全屏、帧率上限、垂直同步、邻近或线性缩放及抗锯齿
· 电脑端支持自定义按键。手机可分别调节摇杆和按键大小、改变不透明度、拖动按键并设置显隐
· 哆啦A梦正式开放，空手也能消耗 35 TP 觉醒，进入持续 40 秒的逆袭形态，切换地图会保留剩余时间
· 逆袭形态受到的伤害减半，空气炮更强、射速更快，还能使用专属菜刀
· 带上哆啦A梦，以专家难度通关任意战役，即可解锁能直接选用、没有变身时限的逆袭形态
· 创作工坊支持绘制地图、放置刷怪区和传送点、编排关卡顺序、连续试玩战役和管理模组
· 模组存档和成就与原版分开保存。启用玩法模组时暂不支持联机

【v0.49 · 联机】
· 建房时先填写房名和人数上限，含房主共 2～4 人，再选战役、起始关卡和角色
· 加入房间后先选角色，再进入房间点击准备。所有队友准备后，房主就能开始游戏
· 房间右侧显示队友名字、角色和准备状态，聊天框用不同颜色区分队友消息与系统提示
· 所有玩家都能重新选择自己的角色。只有房主能更换战役和修改房间设置，修改后队友需要重新准备
· 联机前请确认所有人都已更新至同一版本

【v0.49 · 调整与修复】
· 血条、武器栏和虚拟按键分布在画面两侧，给中间的战斗区域留出更多空间
· 标题、选项和联机大厅支持手机直接点按，也可以在触控选项中启用摇杆操作
· 丧尸的屏外生成距离会随画面比例和镜头缩放调整，联机时也会避开队友的视野
· 调整霰弹枪、刀具和钝器的攻击手感，优化「死亡岛」部分地图的碰撞与遮挡
· 修复联机推击被打断后，角色朝向和行走姿势异常的问题
· 联机开火前动作被打断或锁定目标全部消失时，保留弹药。枪声、枪口特效和震屏跟随实际射击
· 修复联机时肾上腺素对近战、射击和锁定攻击的伤害加成未正确生效的问题
· 修复尸群把角色挤进墙壁、丧尸重叠落地后横向滑行，以及部分角色行走图残留杂色的问题

【v0.48 · 新增】
· 哆啦A梦作为制作中的角色加入调试预览，目前尚未完成，普通游玩暂不开放
· 绿色草药、矿泉水加入丧尸死亡掉落和沿途补给，拾取即可恢复生命或TP，不能放进背包携带

【v0.48 · 修复】
· 修复单人和联机时，玩家被尸群逼到墙角后可能被挤穿墙壁或挤出地图的问题
· 修复丧尸相互拥挤时，身体可能陷入墙内的问题
· 修复「突袭」第四关列车台多只丧尸同时跳下后，可能一起向左高速滑行并穿墙的问题
· 单人全队死亡、联机团灭后回到最近安全屋，恢复出门前的装备、弹药、物资与队伍状态
· 修复经过普通传送点后，复活位置被错误覆盖成战斗地图的问题
· 修复反复死亡后的装备恢复，以及断线队员残留、中途加入队员复活状态异常的问题
· 死亡返回安全屋时不再重复弹出章节总结；队友救援和喷雾原地复活规则不变
· 修复联机角色首次举枪时可能显示错误角色武器图并产生警告的问题
· 安全屋不再自动刷出武器或补给，也不会因低血量额外触发救济物资；地图预摆物资不受影响

【v0.47 · 新增】
· 补全「死亡岛」战役的关卡、关键道具、开门选择、剧情头像和安全屋对话
· 港口撤离加入登船演出，完成后衔接结局与制作人员名单
· 新增可使用的灭火器：喷雾可攻击敌人，也能扑灭挡路的火焰
· 更新日志按版本收纳：点击版本标题展开或收起，默认只展开最新版
· 操作说明按分类独立展开或收起，支持键盘、摇杆、鼠标和手机拖动浏览

【v0.47 · 调整】
· 见切改用推击键，举着武器也能见切；成功时闪光免伤，并继续原来的推击动作与命中
· 提高近战武器暴击率，消防斧为 70%、大锤为 75%，高伤害近战更容易爆头
· 霰弹枪每颗弹丸在 0～160 像素内，基础伤害由 40 渐降至 30，暴击率由 100% 渐降至 20%；端点可在武器数据调整
· 死亡岛第四关港口的无限尸潮基础生成间隔由 3 秒延长至 5 秒
· 监狱内灭火瓶耗尽时自动补给，库存较少时击杀敌人也更容易获得灭火瓶
· 猎杀者突击动作播放完整后再结束后摇；蜘蛛首领会喷出紫色毒液，普通难度命中伤害约 50 点
· 联机时用屏幕边缘箭头提示画外队友方向，配 24 号字玩家编号；队友进入画面后自动隐藏
· 地图火堆会持续灼伤靠近的玩家和敌人，离开后仍会短暂燃烧，扑灭后不再造成接触伤害
· 燃烧伤害提升为普通难度每半秒 15 点，并随难度提高；喷毒特感只在 96～200 像素内发射，毒液射程为 256 像素
· 加强开火镜头反馈，霰弹枪、狙击枪和重武器的震感更明显
· 爆炸会随距离产生多方向画面震动，近距离爆炸冲击更强，远处逐渐减弱
· 丧尸爆头首个动作至少停留 1.5 秒，增强爆头音效并加入颈部喷血特效，单人和联机均生效
· 调整特殊感染者的正面承伤，让正面攻击更有效
· 联机大厅和房间设置更清楚，互联网房间显示延迟，选战役和创建房间更方便
· 优化联机远端角色的移动显示，减少额外滞后与镜头抖动
· 门锁、警报与环境音更完整，远处的警报会随距离减弱
· 补全地图补给与关键道具拾取，并优化物品名称和拾取反馈

【v0.47 · 修复】
· 单人和联机倒地或死亡时会放下携带的油桶，避免任务油桶留在死者身上；自动喷雾成功救活时保留持桶
· 替换辅助品会把原辅助品掉在附近，不再直接覆盖消失；已有辅助品时按功能键确认替换，联机掉落同步显示
· 见切不再打断或重播推击，主机与客户端保持相同的动作节奏；手机与键盘使用同一规则
· 修复被丧尸挤进油桶容器等机关后无法脱身的问题，持续卡住时会纠正到附近可站位置
· 修复关闭机关碰撞后仍然挡路，以及手机切后台、隐藏操作层后可能卡住移动或攻击的问题
· 修复联机燃烧状态与身上火焰显示不一致、持续受火时状态倒计时提前结束的问题
· 修复联机座位更新时可能漏显队友血条的问题
· 修复联机携带油桶外观不同步、客户端无法交付油桶，以及放下后油桶不显示
· 搬桶时不能举枪攻击，但仍可推开贴近的敌人；单人和联机保持一致
· 近战攻击判定只在命中动作期间生效，并随角色移动和转向，不再留在原地误伤
· 联机准备投掷物时就能看到投掷轨迹，无须先按住攻击键
· 撤离演出期间，单人和联机的敌人都会停止行动
· 修复结局切入制作人员名单时报错，以及联机团灭重载后的报错
· 修复联机医疗补给、机关开门后的碰撞与音效不同步等问题
· 修复手机调整按键布局后，确定键可能消失的问题

【v0.46 · 新增】
· 新增「无限尸潮」玩法：进图后先倒计时，随后丧尸一波波涌来，不会停
· 地图上的油桶可以搬到指定容器；集满后尸潮来得更猛，并开启撤离点
· 撤离点要等所有还活着的玩家到齐才会开门，倒地的人不算到齐
· 标题画面的设置改成独立大窗口，音量条更长，并加上了 BGS 音量
· BGS 音量现在真的能调地图环境音了（以前拖动滑条没有效果）

【v0.46 · 调整】
· 野外地图的补给点现在有概率是空的（与原作一致）；
  安全屋里的补给必定出现，不会白跑一趟
· 联机时丧尸的狂暴形态和追击目标更准确，不再出现
  「主机看到它在追人、客机却站着不动」的错位

【v0.46 · 修复】
· 联机时偶尔捡不起地上的普通武器或投掷物（有提示但按键没反应）—— 已修

【v0.45 · 新增】
· 新角色「安雄」可以选了 —— 原作说明书里的爆破手：手枪 / 冲锋枪 / 步枪 /
  霰弹枪 / 榴弹发射器 / 火箭筒 / 四联火箭 / 地对空导弹 / 十字弩 / 空手；
  没画过持枪动作的武器他拿不了（走过去不会出按键提示），安全屋里也有他自己的台词
· 安雄的两个专属能力：
  · 安雄魂 —— 举着枪按觉醒键（耗 TP10），5 秒内**每一次**受到的伤害都变成 1；
    生效中再按一次就续 5 秒（可叠，状态栏显示倒计时与 ×层数），换人也不会消失；
    发动时有他的喊声和一瞬金光
  · 自爆无效体质 —— 自己打出的榴弹 / 火箭爆炸不会伤到自己（零距离爆破）
· 血条右边会列出你身上的状态（安雄魂 / 镇痛剂 / 肾上腺素 / 燃烧 / 过热 …），
  带剩余时间和叠加层数；正负面用颜色区分。状态名统一成中文了
  （以前 Heat / 鎮痛剤 / アドレナリン 混着英文日文）
· 收藏馆多了「角色」「状态」两页：
  · 角色页 —— 每个人的定位、简介、HP / 攻击 / 防御、见切反击、能装备哪些武器、
    被动特性和技能，不用开一局也能查
  · 状态页 —— 安雄魂 / 觉醒 / 镇痛剂 / 肾上腺素 / 燃烧 / 过热 / 武器损耗 / 毅力，
    每条都写了效果、怎么获得、以及要不要占状态栏
· 安雄在选人界面补上了技能介绍（安雄魂），觉醒那行也说明「觉醒键改发安雄魂」，
  不再是一个空的「——」
· 「过热」期间不能换人是原作设定（说明书写着「キャラチェンジ不可」），
  不是按键坏了 —— 状态栏会直接标成「过热·禁换人」，操作提示也会写明原因
· 「开始游戏」前多了一步「游戏模式」：
  · 标准模式 —— 原来的玩法，没有计时压力
  · 计时竞速 —— 屏幕中下方常驻计时器，整局一直在走；每局结束（通关或中途放弃）
    都会留下记录：用时、死亡次数、击杀数
  · 限时挑战 —— 每张关卡都有固定时限（安全屋不计时），倒计时归零就失败。
    击杀能换时间：普通击杀 +0.1 秒，连杀每满 10 人再加 0.5 / 1.0 / 1.5 秒……
    屏幕下方会显示倒计时、连杀数和刚加了多少时间
· 计时竞速 / 限时挑战这两档**不提供存档点**（中途存档等于作弊），
  安全屋里也看不到存档点了
· 标题「其他」里多了三份报表：
  · 竞速记录 —— 每个战役的最佳成绩，以及最近 10 局的明细
  · 限时挑战记录 —— 打到第几关、总用时、最长连杀，一局一条
  · 游玩统计 —— 总游玩时长、局数、通关率、击杀 / 爆头 / 死亡、造成与承受伤害
· 给想直播的玩家加了两个开关（设置页最下面）：
  · 血液颜色 —— 红 / 绿 / 紫 / 灰，默认红；只改「喷血」这类血效，
    枪口火光、爆炸、酸液都不受影响
  · 血液特效 —— 直接关掉喷血动画
· SA 技能和觉醒发动都有音效了（以前按下去只有画面变化，没有声音）

【v0.45 · 修复】
· 限时挑战里死亡复活后，倒计时不见了（像是回到了标准模式）—— 已修；
  回到关卡会接着死之前的剩余时间，不会白送一份新的
· 换完弹刚按下开火就被敌人打中时，有时候子弹没打出去、弹夹却少了 —— 已修
  （这是「削り」：被酸液 / 热攻击命中会直接扣弹夹甚至耐久，一次 -2。
    以前正好在开枪动画中途被扣到 0，那一发就凭空消失；只有 1 发弹夹的榴弹炮、
    火箭筒必踩。现在**已经上膛的那一发一定会打出去**，不会再被吞）
· 被「削り」扣东西时，身上会飘一行橙字：**弹夹 -2 / 耐久 -8**，
  武器被打坏会显示「武器损坏！」—— 以后再看到弹夹变少，能一眼知道是被腐蚀掉的
  （以前只在后台日志里，玩家看不到原因）
· 胖虎用霰弹枪打完没有「收枪」动作 —— 这是他的「コマンドー」被动（机枪 / 霰弹 / 马格南
  打完不僵直），不是动画丢了；换别人拿同一把枪就能看到收枪动作
· 联机时近战打中敌人没有「打中」的音效 —— 已补上（和单机一致）
· 命中音再调大了一档（普通枪械那记默认命中音改成原调之后，这次整体再抬一点）

【v0.44 · 新增】
· 推击有了起手声；真把敌人推出去时另有一记打击音，挥空只响起手那一声
· 推击动作改成三段各自计时：抬手 → 推出 → 收势，出手时机和收招速度不再一刀切
· 远程武器打中敌人有命中打击音了（以前普通枪械打中是静音的）；
  火 / 雷 / 冰 / 酸 武器仍然用自己的属性命中音，不会被盖掉

【v0.44 · 修复】
· 举着枪 / 刀站在手雷、燃烧瓶上按 D 换不了手里的投掷物 —— 已修
  （以前必须先放下武器才能换）
· 冲锋枪 / 步枪 / 轻机枪的枪声比别的枪响一大截，会把命中音、僵尸叫、脚步盖掉
  —— 已压到和手枪同一档；霰弹枪也顺手压低了一点
· 打中敌人的「命中音」偏小、经常被枪声盖住 —— 已整体调大一档；
  普通枪械那记默认命中音还改回了原调（以前是升调的，听着偏尖）
· 狂暴丧尸变回普通形态后，有一部分走路不再踏步、整张图平移 —— 已修
· 狂暴丧尸力竭时，趴下的姿势只闪一下就又站起来 —— 现在会稳稳趴满 1 秒再起身
· 联机时主机与客户端都看不到近战攻击的「武器动作图」—— 拿刀 / 球棒 / 斧头
  挥击时，本该单独画出来的那把武器一直不出现；现在与单机一致
· 联机时角色倒地 / 阵亡没有倒下音效 —— 已补上
· 联机时使用急救喷雾、鎮痛剤、アドレナリン 没有使用音效，屏幕也不闪 —— 已修好
· 联机时捡起武器 / 投掷物 / 急救喷雾没有拾取音 —— 已补上
· 联机时队友开枪打中敌人的命中音，在没配命中特效的武器上完全听不到 —— 已修

【v0.43 · 新增】
· 设置里新增四项灯光 / 画面选项：灯光闪烁（动态 / 静态）、人物影子、遮挡阴影、
  影子质量（低 / 中 / 高）。手机一开灯就卡的话，把「人物影子」「遮挡阴影」关掉、
  把影子质量调到低，会明显顺很多；想让画面更稳也可以把灯光设成「静态」
· 狂暴丧尸跑一阵（约 10 秒）会力竭趴下 1 秒，然后变回普通丧尸接着追；
  以前围殴时它永远不会累（只算"真在跑"的时间），现在站着打也算消耗

【v0.43 · 修复】
· 弹药数字、右下角按键提示、存档成功的提示等文字，有时会变成别的字
  （数字变字母、中文变成别的字，还时好时坏）—— 已修好
· 小夫 / 静香捡起 M202 四联火箭、便携式地对空导弹后会整个变成大雄；
  现在谁没画过这把武器的持枪动作，就谁也拿不了它（走过去不会出按键提示）
· 火箭筒打空弹夹后，人物会跳成别的图形（图标 / 倒地姿势）—— 已换成正常的空仓站姿
· 死亡队友倒下时人还站着；最后一个角色阵亡时放的是上一个角色的音效 —— 已修
· 进联机战斗后大厅背景音乐还在响 —— 已修
· 贴着墙换枪时旧枪会掉到墙的另一侧 —— 现在只会掉在自己脚下附近
· 联机里替换武器会换错格子（举着第 1 格却换掉第 2 格）—— 已和单机统一
· 联机投掷瞄准时不能调距离、不能原地转身 —— 已和单机一致
· 玩家昵称、联机大厅的提示文字字号不规整、字发虚 —— 已调清晰
· 标题画面设置项变多后，最后一行「返回」被挤出屏幕外 —— 已修
"""


var _update_log_panel: Control = null
var _log_content: VBoxContainer = null
var _log_sections: Array[Dictionary] = []
var _log_selected_index: int = 0
var _log_clip_height: float = 0.0
var _scroll_log_y: float = 0.0


func _wrap_text_to_width(text: String, max_w: float, font_size: int, continuation_indent: String = "") -> Array[String]:
	var out: Array[String] = []
	var prefix: String = ""
	var current: String = ""
	for i: int in text.length():
		var ch: String = text[i]
		if current.is_empty() or _measure_text(prefix + current + ch, font_size).x <= max_w:
			current += ch
		else:
			out.append(prefix + current)
			prefix = continuation_indent
			current = ch
	if not current.is_empty():
		out.append(prefix + current)
	return out


func _measure_text(text: String, font_size: int) -> Vector2:
	return Global.get_ui_font().get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size)


func _make_menu_gradient_label(caption: String, pos: Vector2, pixels: int, index: int) -> GradientLabel:
	var l := GradientLabel.new()
	l.text = caption
	l.position = pos
	l.text_font_size = pixels
	l.color_index = index
	return l


func _open_update_log(play_sfx: bool = true) -> void:
	if _update_log_panel != null:
		return
	if play_sfx:
		Global.play_ui_sfx("confirm", sfx_confirm_path)
	var panel := Control.new()
	panel.name = "UpdateLogPanel"
	panel.set_anchors_preset(Control.PRESET_FULL_RECT)
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE

	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.55)
	dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.add_child(dim)

	## 与 controls_guide（操作说明）完全同款窗口：960×840 居中，WindowBg 整图拉伸
	## （默认 STRETCH_SCALE，渐变条平铺会出色带）+ WindowFrame 九宫（margins 20）。
	var win := Control.new()
	win.name = "LogWindow"
	win.size = Vector2(960, 840)
	## 同上：按**当前**画布尺寸居中，别写死 1280。
	win.position = ((get_viewport_rect().size - win.size) * 0.5).floor()
	panel.add_child(win)

	var bg := TextureRect.new()
	bg.texture = load("res://art/System/Window background color.png")
	bg.size = win.size
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	win.add_child(bg)

	var frame := NinePatchRect.new()
	frame.texture = load("res://art/System/Window frame.png")
	frame.patch_margin_left = 20
	frame.patch_margin_top = 20
	frame.patch_margin_right = 20
	frame.patch_margin_bottom = 20
	frame.size = win.size
	frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
	win.add_child(frame)

	# 标题 36px，两帧后按实际宽居中（GradientLabel 首帧测宽不稳）
	var title := _make_menu_gradient_label("更 新 日 志", Vector2.ZERO, 36, text_color_index)
	win.add_child(title)
	## 居中走 resized 信号跟随——GradientLabel 内部重建时序不稳，帧等待测宽仍会偏；
	## 信号在每次 size 变化时自动回正（2026-09-17 用户反馈"还是不够居中"）。
	title.resized.connect(func() -> void:
		title.position.x = (win.size.x - title.size.x) / 2.0
	)
	title.position.y = 20.0

	# 分隔线（操作说明同款）
	var sep := ColorRect.new()
	sep.color = Color(0.5, 0.5, 0.7, 0.5)
	sep.position = Vector2(24, 72)
	sep.size = Vector2(win.size.x - 48, 2)
	sep.mouse_filter = Control.MOUSE_FILTER_IGNORE
	win.add_child(sep)

	# 滚动裁剪区 + VBox 自动排版（操作说明同款，杜绝手算行高溢出）
	var clip := Control.new()
	clip.name = "ScrollClip"
	clip.position = Vector2(28, 88)
	clip.size = Vector2(win.size.x - 56, win.size.y - 88 - 52)
	clip.clip_contents = true
	clip.mouse_filter = Control.MOUSE_FILTER_IGNORE
	win.add_child(clip)

	var flow := VBoxContainer.new()
	flow.name = "Content"
	flow.position = Vector2(6, 6)
	## 不显式设 size（对齐 controls_guide）：高度由子行 min 自动撑起，size.y 才能用于滚动量程
	flow.add_theme_constant_override("separation", 8)
	clip.add_child(flow)
	_log_content = flow
	_log_clip_height = clip.size.y
	_scroll_log_y = 0.0

	# 历史正文仍保留在同一份数据中；按版本分组，不丢弃旧版段落。
	var body_w: float = clip.size.x - 24.0
	flow.custom_minimum_size.x = body_w
	_log_sections.clear()
	_log_selected_index = 0
	for entry: Dictionary in get_changelog_versions():
		_add_changelog_version(flow, entry, body_w)
	_log_selected_index = 0
	_refresh_changelog_labels()

	# 底部提示（文案按平台取：手机用触摸层的摇杆 / 取消按钮名）
	var hint_text: String = "←→ 选版本  点击/确定 展开收起  ↑↓/滚轮 滚动  Esc 返回" if not Global.is_mobile_platform() \
		else "点击版本 展开/收起  摇杆上下 滚动  %s 返回" % Global.key_hint(&"取消键")
	var hint := _make_menu_gradient_label(hint_text, Vector2(24, win.size.y - 46.0), 24, text_color_index)
	win.add_child(hint)
	Pointer.action(win, _close_update_log)

	add_child(panel)
	_update_log_panel = panel
	print("[标题画面] 打开更新日志（v%s）" % str(ProjectSettings.get_setting("application/config/version", "")))


## 按首次出现的版本分组，同版的新增/调整/修复以及空行均原样保留。
static func get_changelog_versions() -> Array[Dictionary]:
	var versions: Array[Dictionary] = []
	var lines: PackedStringArray = CHANGELOG_BODY.split("\n")
	for line_index: int in range(lines.size()):
		var line: String = lines[line_index]
		if line.begins_with("【v"):
			var version: String = line.trim_prefix("【").get_slice(" ", 0)
			if versions.is_empty() or versions.back()["version"] != version:
				versions.append({"version": version, "body": ""})
		if not versions.is_empty():
			var index: int = versions.size() - 1
			versions[index]["body"] += line + ("\n" if line_index < lines.size() - 1 else "")
	return versions


func _add_changelog_version(flow: VBoxContainer, entry: Dictionary, body_w: float) -> void:
	var index: int = _log_sections.size()
	var section := VBoxContainer.new()
	section.name = "Version" + str(entry["version"]).replace(".", "_")
	section.add_theme_constant_override("separation", 8)
	flow.add_child(section)
	var button := Button.new()
	button.name = "Header"
	button.toggle_mode = true
	button.focus_mode = Control.FOCUS_NONE
	button.custom_minimum_size = Vector2(body_w, 48)
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.12, 0.16, 0.25, 0.85)
	style.border_color = Color(0.5, 0.5, 0.7, 0.7)
	style.set_border_width_all(1)
	button.add_theme_stylebox_override("normal", style)
	var selected_style: StyleBoxFlat = style.duplicate()
	selected_style.border_color = Color(1, 0.95, 0.55)
	button.add_theme_stylebox_override("pressed", selected_style)
	button.add_theme_stylebox_override("hover", selected_style)
	section.add_child(button)
	var label := Label.new()
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	label.offset_left = 12
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	Global.apply_hint_font(label, CHANGELOG_FONT_SIZE)
	button.add_child(label)
	var body := VBoxContainer.new()
	body.name = "Body"
	body.add_theme_constant_override("separation", 8)
	section.add_child(body)
	for line: String in str(entry["body"]).split("\n"):
		if line.strip_edges().is_empty():
			continue
		for piece: String in _wrap_text_to_width(line, body_w, CHANGELOG_FONT_SIZE, "  "):
			var lbl := Label.new()
			lbl.text = piece
			Global.apply_hint_font(lbl, CHANGELOG_FONT_SIZE)
			Global.apply_text_shadow(lbl)
			lbl.add_theme_color_override("font_color", Color(1, 0.95, 0.55) if piece.begins_with("【") else Color.WHITE)
			_add_changelog_row(body, lbl)
	_log_sections.append({"version": entry["version"], "root": section,
		"button": button, "label": label, "body": body})
	button.toggled.connect(_set_changelog_expanded.bind(index))
	button.set_pressed_no_signal(index == 0)
	_set_changelog_expanded(index == 0, index)


func _set_changelog_expanded(expanded: bool, index: int) -> void:
	if index < 0 or index >= _log_sections.size():
		return
	_log_selected_index = index
	var entry: Dictionary = _log_sections[index]
	(entry["body"] as VBoxContainer).visible = expanded
	_refresh_changelog_labels()
	call_deferred("_refresh_changelog_layout")


func _refresh_changelog_labels() -> void:
	for i: int in range(_log_sections.size()):
		var entry: Dictionary = _log_sections[i]
		var expanded: bool = (entry["body"] as Control).visible
		var suffix: String = CHANGELOG_VERSION_TEXT.trim_prefix(str(entry["version"])) + " · 最新" if i == 0 else ""
		(entry["label"] as Label).text = "%s%s %s %s" % ["> " if i == _log_selected_index else "  ",
			"[-]" if expanded else "[+]", entry["version"], suffix]


func _refresh_changelog_layout(reveal_selected: bool = false) -> void:
	if not is_instance_valid(_log_content):
		return
	_log_content.size.y = _log_content.get_combined_minimum_size().y
	if reveal_selected and not _log_sections.is_empty():
		var header: Control = _log_sections[_log_selected_index]["root"]
		_scroll_log_y = header.position.y
	_scroll_update_log(0.0)


func _select_changelog_version(step: int) -> void:
	if _log_sections.is_empty():
		return
	_log_selected_index = wrapi(_log_selected_index + step, 0, _log_sections.size())
	_refresh_changelog_labels()
	call_deferred("_refresh_changelog_layout", true)


## 更新日志正文行挂进 VBox。
## 32px 行高下限（24px 字号的 12 整数倍）：12px 基底像素字实际渲染格比字体报告的
## 高度更高，按 min size 算会"恰好塞下"→ 滚动范围恒 0、末行被裁剪边切掉
## （2026-09-17 用户反馈：还是不能滚）。
func _add_changelog_row(flow: VBoxContainer, lbl: Label) -> void:
	lbl.custom_minimum_size = Vector2(0, 32)
	flow.add_child(lbl)


## 更新日志滚动（内容高于裁剪区时 ↑↓/滚轮 平移 VBox）。
## 更新日志滚动（2026-09-17 手感对齐 controls_guide）：↑↓ 按住连续滚 420px/s + 滚轮。
## 在 _process 里驱动；不显式设 VBox size，量程用 get_combined_minimum_size().y。
func _process_log_scroll(delta: float) -> void:
	if _log_content == null or not is_instance_valid(_log_content):
		return
	var dir: float = 0.0
	if Input.is_action_pressed("上"):
		dir -= 1.0
	if Input.is_action_pressed("下"):
		dir += 1.0
	_scroll_log_y = clampf(_scroll_log_y + dir * 420.0 * delta, 0.0, _log_scroll_max())
	_log_content.position.y = 6.0 - _scroll_log_y


func _log_scroll_max() -> float:
	if _log_content == null or not is_instance_valid(_log_content):
		return 0.0
	return maxf(0.0, _log_content.get_combined_minimum_size().y - _log_clip_height)


func _scroll_update_log(delta_y: float) -> void:
	_scroll_log_y = clampf(_scroll_log_y + delta_y, 0.0, _log_scroll_max())
	_log_content.position.y = 6.0 - _scroll_log_y


func _close_update_log() -> void:
	if _update_log_panel != null and is_instance_valid(_update_log_panel):
		_update_log_panel.queue_free()
	_update_log_panel = null
	_log_content = null
	_log_sections.clear()
	_log_selected_index = 0
	_scroll_log_y = 0.0
	Global.play_ui_sfx("cursor", sfx_cursor_path)


func _process(delta: float) -> void:
	# 旧式光标叠加页要用摇杆，主菜单和设置页直接点按。
	var direct := not _blocked()
	if _nav:
		_nav.visible = direct
	if direct != is_in_group(&"direct_touch_ui"):
		if direct:
			add_to_group(&"direct_touch_ui")
		else:
			remove_from_group(&"direct_touch_ui")
	if _update_log_panel != null:
		_process_log_scroll(delta)


func _input(event: InputEvent) -> void:
	if _in_settings:
		return
	# ── 成就页（2026-10-02）：打开时吞掉全部菜单输入（与下方 F1 更新日志同款做法）──
	# 按键由叠加层自己处理并关闭它，这里只需不把同一按键再喂给菜单。
	if _achievements_overlay != null:
		return
	# ── 存档槽位叠加层（2026-10-03）：打开时吞掉全部菜单输入（按键由叠加层自己处理）──
	if _slot_overlay != null:
		return
	# ── 收藏馆叠加层（2026-10-23）：同上，按键全交给收藏馆自己处理 ──
	if _collection_overlay != null:
		return
	# ── 记录报表叠加层（2026-11-10）：同上 ──
	if _records_overlay != null:
		return
	# ── F1 更新日志（2026-09-17）：打开时吞掉全部菜单输入，F1/Esc 关闭，确定键展开/收起选中版本 ──
	var f1_pressed: bool = event is InputEventKey and event.pressed and not event.echo \
			and (event as InputEventKey).keycode == KEY_F1
	if _update_log_panel != null:
		if f1_pressed or event.is_action_pressed("取消键") or Pointer.back(event):
			get_viewport().set_input_as_handled()
			_close_update_log()
			return
		if event.is_action_pressed("确定键") and not _log_sections.is_empty():
			var button: Button = _log_sections[_log_selected_index]["button"]
			button.button_pressed = not button.button_pressed
			get_viewport().set_input_as_handled()
			return
		if event.is_action_pressed("左") or event.is_action_pressed("右"):
			_select_changelog_version(-1 if event.is_action_pressed("左") else 1)
			get_viewport().set_input_as_handled()
			return
		# 滚动：滚轮（↑↓ 的连续滚动在 _process 驱动，这里不再叠加按键跳变，
		# 否则第一次按下会先瞬移 48px 再开始滑——2026-09-17 用户反馈）
		if event is InputEventMouseButton and event.pressed:
			if event.button_index == MOUSE_BUTTON_WHEEL_UP:
				_scroll_update_log(-48.0)
			elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
				_scroll_update_log(48.0)
			return
		return
	if f1_pressed:
		_open_update_log()
		return

	var viewport := get_viewport()
	if _nav and _nav.navigate(event):
		viewport.set_input_as_handled()


func _on_chosen(action: String) -> void:
	if _blocked():
		return
	match action:
		"单人战役", "计时竞速", "限时挑战":
			Global.run_mode = ["单人战役", "计时竞速", "限时挑战"].find(action)
			get_tree().change_scene_to_file("res://scene/campaign_select.tscn")
		"继续游戏":
			_go_to_load_game()
		"联机游戏":
			_go_to_network_lobby()
		"收藏馆":
			_open_collection()
		"操作说明":
			_go_to_controls_guide()
		"成就":
			_open_achievements()
		"竞速记录":
			_open_records(0)
		"限时挑战记录":
			_open_records(2)
		"游玩统计":
			_open_records(1)
		"更新日志":
			_open_update_log(false)
		"退出游戏":
			_quit_game()
		_:
			if action in SETTINGS.TABS:
				_enter_settings(SETTINGS.TABS.find(action))


func _go_to_controls_guide() -> void:
	if ResourceLoader.exists(controls_guide_scene):
		var err: Error = get_tree().change_scene_to_file(controls_guide_scene)
		if err != OK:
			printerr("[标题画面] 操作说明场景切换失败: %d" % err)
		return
	print("[标题画面] 操作说明界面尚未实现（内容待用户确认）")


# ═══════════════════════════════════════
# 成就页（2026-10-02）
# ═══════════════════════════════════════
var _achievements_overlay: Control = null


func _open_achievements() -> void:
	if _achievements_overlay != null:
		return
	_achievements_overlay = ACHIEVEMENTS_MENU.new()
	add_child(_achievements_overlay)
	_achievements_overlay.connect("closed", _close_achievements)


func _close_achievements() -> void:
	if _achievements_overlay == null:
		return
	_achievements_overlay.queue_free()
	_achievements_overlay = null


# ═══════════════════════════════════════
# 收藏馆（2026-10-23）
# ═══════════════════════════════════════
var _collection_overlay: Control = null
var _records_overlay: Control = null


## 打开收藏馆（叠加在标题之上；关闭后销毁）。
func _open_collection() -> void:
	if _collection_overlay != null:
		return
	_collection_overlay = COLLECTION_MENU.new()
	add_child(_collection_overlay)
	_collection_overlay.connect("closed", _close_collection)


func _close_collection() -> void:
	if _collection_overlay == null:
		return
	_collection_overlay.queue_free()
	_collection_overlay = null


# ═══════════════════════════════════════
# 继续游戏（读档，2026-10-03）
# ═══════════════════════════════════════
var _slot_overlay: Node = null

## 「继续游戏」：有档 → 打开槽位选择（读取模式）；无档 → 原地提示一下。
func _go_to_load_game() -> void:
	if not SAVE_MANAGER.has_any_save():
		_show_no_save_hint()
		return
	if _slot_overlay != null:
		return
	_slot_overlay = SAVE_SLOT_MENU.new()
	_slot_overlay.setup(SAVE_SLOT_MENU.Mode.LOAD, false)
	_slot_overlay.connect("chosen", _on_load_slot_chosen)
	_slot_overlay.connect("closed", _on_slot_overlay_closed)
	add_child(_slot_overlay)


func _on_slot_overlay_closed() -> void:
	_slot_overlay = null


func _on_load_slot_chosen(idx: int) -> void:
	_slot_overlay = null
	## 载入 + 切图由 Global 统一负责（恢复队伍/场景/难度，并把玩家落回存档点）。
	if not Global.load_from_slot(idx):
		var reason: String = Global.last_load_error()
		_show_no_save_hint("读取失败：%s" % (reason if not reason.is_empty() else "存档已损坏或场景缺失"))


## 窗口内的一条临时提示（无档 / 读取失败），约 1.6s 后消失。
func _show_no_save_hint(text: String = "还没有存档 —— 去游戏里的存档点存一个吧") -> void:
	_toast.text = text
	await get_tree().create_timer(2.0).timeout
	if is_instance_valid(_toast) and _toast.text == text:
		_toast.text = ""


const SAVE_MANAGER := preload("res://script/save_manager.gd")
const SAVE_SLOT_MENU := preload("res://script/ui/save_slot_menu.gd")


## 成就页脚本（**preload 常量而不是 class_name**：本项目 class_name 不进全局类缓存，
## 跨文件按名字引用会在 headless / 导出时报 Parse Error）。
const ACHIEVEMENTS_MENU := preload("res://script/ui/achievements_menu.gd")
## 收藏馆页脚本（同上：preload，不用 class_name）。
const COLLECTION_MENU := preload("res://script/ui/collection_menu.gd")
## 竞速记录 / 游玩统计（2026-11-10）：同一个报表页，用 page 区分。
const RECORDS_MENU := preload("res://script/ui/records_menu.gd")


func _go_to_network_lobby() -> void:
	const lobby_scene := "res://scene/network_lobby.tscn"
	print("[标题画面] 联机游戏 → 大厅")
	var err: Error = get_tree().change_scene_to_file(lobby_scene)
	if err != OK:
		printerr("[标题画面] 大厅场景切换失败: %s (err=%d)" % [lobby_scene, err])

## 竞速记录（page=0）/ 游玩统计（page=1）/ 限时挑战记录（page=2）。
func _open_records(page: int) -> void:
	if _records_overlay != null:
		return
	var menu: Control = RECORDS_MENU.new()
	menu.set("page", page)
	_records_overlay = menu
	add_child(menu)
	menu.connect("closed", _close_records)


func _close_records() -> void:
	if _records_overlay == null:
		return
	_records_overlay.queue_free()
	_records_overlay = null


func _quit_game() -> void:
	print("[标题画面] 退出游戏")
	get_tree().quit()
