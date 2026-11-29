extends RefCounted

## ── 架构定位 ──
## 系统：镜头反馈 ｜ 层：本地表现
## 联机：只消费已确认的开火/爆炸表现事件，不发送新 RPC，不参与伤害与随机弹道。
## 职责：按本机玩家位置计算爆炸衰减；仅开火者本人收到武器震动。

const EXPLOSION_MIN_RANGE: float = 192.0
const EXPLOSION_RANGE_MULT: float = 4.0
const EXPLOSION_DURATION: float = 0.38
const SHOT_DURATION: float = 0.14


static func explosion_amplitude(distance: float, blast_radius: float) -> float:
	if not is_finite(distance) or not is_finite(blast_radius) or blast_radius <= 0.0:
		return 0.0
	var reach: float = maxf(EXPLOSION_MIN_RANGE, blast_radius * EXPLOSION_RANGE_MULT)
	var falloff: float = clampf(1.0 - maxf(0.0, distance) / reach, 0.0, 1.0)
	return clampf(blast_radius / 12.0, 5.0, 15.0) * falloff * falloff


static func explosion(context: Node, center: Vector2, blast_radius: float) -> void:
	var player: Node2D = _local_player(context)
	if not is_instance_valid(player):
		return
	_request(context, explosion_amplitude(player.global_position.distance_to(center), blast_radius), EXPLOSION_DURATION)


static func weapon_fired(shooter: Node2D, weapon: Resource) -> void:
	if not is_instance_valid(shooter) or weapon == null or not bool(weapon.get("is_ranged")):
		return
	var amplitude: float = float(weapon.get("screen_shake_amplitude"))
	if amplitude <= 0.0 or _local_player(shooter) != shooter:
		return
	_request(shooter, amplitude, SHOT_DURATION)


static func _local_player(context: Node) -> Node2D:
	if not is_instance_valid(context) or not context.is_inside_tree():
		return null
	var registry: Node = context.get_tree().root.get_node_or_null("Players")
	if registry == null:
		return null
	var player: Node2D = registry.call("get_local_entity") as Node2D
	return player if is_instance_valid(player) and player.is_inside_tree() else null


static func _request(context: Node, amplitude: float, duration: float) -> void:
	if amplitude <= 0.0 or not is_instance_valid(context) or not context.is_inside_tree():
		return
	var camera: Camera2D = context.get_viewport().get_camera_2d()
	if is_instance_valid(camera) and camera.has_method("add_screen_shake"):
		camera.call("add_screen_shake", amplitude, duration)
