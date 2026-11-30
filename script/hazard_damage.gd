extends RefCounted

## 火海与地图接触火堆共用的伤害入口。只在单机/Host 结算，保持房间火焰开关、
## 友伤、角色免疫、元素附加、死亡和座位 HP 同步均由既有 take_damage 处理。
const HIT := preload("res://script/hit_resolver.gd")


static func apply_radius(tree: SceneTree, center: Vector2, radius: float, damage: float,
		element: int, hurt_players: bool = true, hurt_enemies: bool = true,
		source_owner: Node = null, source_is_player_origin: bool = false) -> void:
	if tree == null or radius <= 0.0 or not HIT.is_damage_authority():
		return
	var targets: Array[Node] = []
	if hurt_enemies:
		targets = HIT.damage_targets(tree)
	if hurt_players and HIT.hazard_hurts_players():
		for player: Node in tree.get_nodes_in_group(&"player"):
			if not targets.has(player):
				targets.append(player)
	for target: Node in targets:
		if not is_instance_valid(target) or target.is_queued_for_deletion() or not target is Node2D:
			continue
		if target.get("_is_dead") == true or target.get("_is_dying") == true:
			continue
		if not target.has_method("take_damage") or (target as Node2D).global_position.distance_squared_to(center) > radius * radius:
			continue
		# source_id=0：周期伤害不被攻击源去重吞掉。参数顺序与玩家/敌人原接口一致。
		if target.is_in_group(&"player"):
			target.take_damage(maxf(0.0, damage), 0.0, Vector2.ZERO, false, 0.0, 0.0,
				0, element, false, source_owner, source_is_player_origin)
		else:
			target.take_damage(maxf(0.0, damage), 0.0, Vector2.ZERO, false, 0.0, 0.0, 0, element)
