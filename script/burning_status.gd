extends RefCounted

## 玩家与敌人共用的燃烧 DoT；每 0.5 秒一次，普通难度 15 点。
## 仅权威端调用伤害查询；不能在 Client 再乘倍率或预测扣血。
const DURATION: float = 4.0
const TICK_INTERVAL: float = 0.5
const BASE_TICK_DAMAGE: float = 15.0
const BASE_DPS: float = BASE_TICK_DAMAGE / TICK_INTERVAL


static func tick_damage() -> float:
	return BASE_TICK_DAMAGE * Global.difficulty_enemy_damage()
