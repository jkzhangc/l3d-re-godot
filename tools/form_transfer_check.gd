extends SceneTree

const SESSION = preload("res://script/flow/game_session.gd")

func _init() -> void:
	_run.call_deferred()


func _run() -> void:
	await process_frame
	var registry = root.get_node("Players")
	registry.clear_seats()
	var seat = load("res://script/player_state.gd").new()
	var base = load("res://object/character_doraemon.tres")
	seat.init_from_character(base)
	registry.add_seat(seat)
	registry.set_active_seat(0)
	registry.seats_authored = true
	for path in ["res://scene/maps/突袭-第一关-街道.tscn", "res://scene/maps/突袭-第二关-学校内部.tscn"]:
		var result = SESSION.request_map(self, path)
		assert(result == OK)
		for i in 60:
			await physics_frame
		var player = registry.get_local_entity()
		if path.contains("街道"):
			seat.current_tp = base.form_tp_cost
			var activated = player._activate_awaken_core()
			assert(activated)
			player._update_awaken(12.5)
		print("FORM_MAP ", player.current_character.character_id, " ", seat.form_seconds_left)
		assert(player.current_character == seat.temporary_form)
		assert(seat.get_combat_weapon("secondary") == base.awaken_form.innate_secondary)
	assert(seat.form_seconds_left > 0 and seat.form_seconds_left < base.form_duration - 12.5)
	print("FORM_TRANSFER_PASS")
	quit()
