extends Node

const ARENA_W := 800.0
const ARENA_H := 500.0
const PLAYER_RADIUS := 16.0
const COIN_RADIUS := 10.0
const GOLD_COIN_RADIUS := 13.0
const COIN_COUNT := 8
const MOVE_SPEED := 240.0
const DASH_SPEED := 560.0
const DASH_DURATION := 0.18
const DASH_COOLDOWN := 1.6
const MAX_BOTS := 4
const MAX_EVENTS := 12

var room_name: String = "arena-1"
var tick: int = 0
var next_coin_id: int = 1
var next_bot_id: int = -1
var players: Dictionary = {}
var coins: Array = []
var recent_events: Array = []


func _ready() -> void:
	randomize()
	multiplayer.peer_connected.connect(_on_peer_connected)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	_spawn_initial_coins()
	_push_event("Arena initialized on Cloudflare Workers")
	print("[arena_server] ready as server=", multiplayer.is_server())


func _has_human_peers() -> bool:
	for pid in players:
		if not players[pid]["is_bot"]:
			return true
	return false


func _count_bots() -> int:
	var n := 0
	for pid in players:
		if players[pid]["is_bot"]:
			n += 1
	return n


func _count_humans() -> int:
	var n := 0
	for pid in players:
		if not players[pid]["is_bot"]:
			n += 1
	return n


func _push_event(msg: String) -> void:
	recent_events.append({
		"tick": tick,
		"message": msg,
	})
	while recent_events.size() > MAX_EVENTS:
		recent_events.pop_front()


func _spawn_initial_coins() -> void:
	coins.clear()
	for i in range(COIN_COUNT):
		coins.append(_make_coin())


func _make_coin() -> Dictionary:
	var is_gold := randf() < 0.2
	var radius := GOLD_COIN_RADIUS if is_gold else COIN_RADIUS
	var value := 3 if is_gold else 1
	var margin := radius + 24.0
	var cx := randf_range(margin, ARENA_W - margin)
	var cy := randf_range(margin, ARENA_H - margin)
	var coin := {
		"id": next_coin_id,
		"x": cx,
		"y": cy,
		"r": radius,
		"value": value,
	}
	next_coin_id += 1
	return coin


func _make_player(id: int, p_name: String, is_bot: bool) -> Dictionary:
	var margin := PLAYER_RADIUS + 40.0
	return {
		"id": id,
		"name": p_name,
		"x": randf_range(margin, ARENA_W - margin),
		"y": randf_range(margin, ARENA_H - margin),
		"vx": 0.0,
		"vy": 0.0,
		"dir_x": 1.0,
		"dir_y": 0.0,
		"input_x": 0.0,
		"input_y": 0.0,
		"dash_queued": false,
		"dash_time": 0.0,
		"dash_cd": 0.0,
		"score": 0,
		"color_idx": absi(id) % 8,
		"is_bot": is_bot,
		"joined_tick": tick,
	}


func _sanitize_name(raw: String, fallback: String) -> String:
	var cleaned := raw.strip_edges().replace("\n", " ").replace("\r", " ").replace("\t", " ")
	if cleaned.length() > 16:
		cleaned = cleaned.substr(0, 16).strip_edges()
	if cleaned.is_empty():
		return fallback
	return cleaned


func _on_peer_connected(id: int) -> void:
	var default_name := "Player #%d" % id
	players[id] = _make_player(id, default_name, false)
	var msg := "%s connected" % default_name
	_push_event(msg)
	print("[arena_server] ", msg)
	sync_snapshot.rpc_id(id, _build_compact_snapshot())


func _on_peer_disconnected(id: int) -> void:
	if not players.has(id):
		return
	var p_name: String = players[id]["name"]
	players.erase(id)
	var msg := "%s left the arena" % p_name
	_push_event(msg)
	print("[arena_server] ", msg)
	if _has_human_peers():
		on_system_event.rpc(msg)
		sync_snapshot.rpc(_build_compact_snapshot())


@rpc("any_peer", "call_remote", "reliable")
func join_arena(player_name: String) -> void:
	var sender_id := multiplayer.get_remote_sender_id()
	var clean_name := _sanitize_name(player_name, "Player #%d" % sender_id)
	if not players.has(sender_id):
		players[sender_id] = _make_player(sender_id, clean_name, false)
	else:
		players[sender_id]["name"] = clean_name
	var msg := "%s joined the arena" % clean_name
	_push_event(msg)
	if _has_human_peers():
		on_system_event.rpc(msg)
		sync_snapshot.rpc(_build_compact_snapshot())


@rpc("any_peer", "call_remote", "unreliable_ordered")
func submit_input(dx: float, dy: float, dash: bool) -> void:
	var sender_id := multiplayer.get_remote_sender_id()
	if not players.has(sender_id):
		return
	if not is_finite(dx):
		dx = 0.0
	if not is_finite(dy):
		dy = 0.0
	var vec := Vector2(dx, dy)
	if vec.length_squared() > 1.0:
		vec = vec.normalized()
	var p: Dictionary = players[sender_id]
	p["input_x"] = vec.x
	p["input_y"] = vec.y
	if dash:
		p["dash_queued"] = true


@rpc("any_peer", "call_remote", "reliable")
func ping_server(client_msec: int) -> void:
	var sender_id := multiplayer.get_remote_sender_id()
	pong_client.rpc_id(sender_id, client_msec, tick)


@rpc("authority", "call_remote", "reliable")
func pong_client(client_msec: int, server_tick: int) -> void:
	pass


@rpc("authority", "call_remote", "unreliable_ordered")
func sync_snapshot(snapshot: Dictionary) -> void:
	pass


@rpc("authority", "call_remote", "reliable")
func on_coin_collected(peer_id: int, coin_id: int, x: float, y: float, value: int, new_score: int) -> void:
	pass


@rpc("authority", "call_remote", "reliable")
func on_system_event(message: String) -> void:
	pass


func _step_bot_ai(p: Dictionary) -> void:
	if coins.is_empty():
		p["input_x"] = 0.0
		p["input_y"] = 0.0
		return

	var px: float = p["x"]
	var py: float = p["y"]
	var best_coin: Dictionary = coins[0]
	var best_metric := INF
	var best_dist := INF

	for coin in coins:
		var dist := Vector2(coin["x"] - px, coin["y"] - py).length()
		var weight := 0.65 if coin["value"] > 1 else 1.0
		var metric := dist * weight
		if metric < best_metric:
			best_metric = metric
			best_dist = dist
			best_coin = coin

	var delta_vec := Vector2(best_coin["x"] - px, best_coin["y"] - py)
	if delta_vec.length_squared() > 1.0:
		var dir := delta_vec.normalized()
		p["input_x"] = dir.x
		p["input_y"] = dir.y
	else:
		p["input_x"] = 0.0
		p["input_y"] = 0.0

	if best_dist > 110.0 and p["dash_cd"] <= 0.0 and randf() < 0.08:
		p["dash_queued"] = true


func _process(delta: float) -> void:
	if delta <= 0.0:
		return

	tick += 1
	var has_humans := _has_human_peers()

	# 1. Update inputs, dash timers, velocities, and clamped positions
	for pid in players:
		var p: Dictionary = players[pid]
		if p["is_bot"]:
			_step_bot_ai(p)

		p["dash_cd"] = maxf(0.0, p["dash_cd"] - delta)

		var in_vec := Vector2(p["input_x"], p["input_y"])
		if in_vec.length_squared() > 0.01:
			var n := in_vec.normalized()
			p["dir_x"] = n.x
			p["dir_y"] = n.y

		if p["dash_queued"]:
			p["dash_queued"] = false
			if p["dash_cd"] <= 0.0 and p["dash_time"] <= 0.0:
				p["dash_time"] = DASH_DURATION
				p["dash_cd"] = DASH_COOLDOWN

		var vx := 0.0
		var vy := 0.0
		if p["dash_time"] > 0.0:
			p["dash_time"] = maxf(0.0, p["dash_time"] - delta)
			vx = p["dir_x"] * DASH_SPEED
			vy = p["dir_y"] * DASH_SPEED
		else:
			vx = p["input_x"] * MOVE_SPEED
			vy = p["input_y"] * MOVE_SPEED

		p["vx"] = vx
		p["vy"] = vy
		p["x"] = clampf(p["x"] + vx * delta, PLAYER_RADIUS, ARENA_W - PLAYER_RADIUS)
		p["y"] = clampf(p["y"] + vy * delta, PLAYER_RADIUS, ARENA_H - PLAYER_RADIUS)

	# 2. Soft player-player separation
	var ids := players.keys()
	var min_sep := PLAYER_RADIUS * 2.0
	for i in range(ids.size()):
		for j in range(i + 1, ids.size()):
			var a: Dictionary = players[ids[i]]
			var b: Dictionary = players[ids[j]]
			var diff := Vector2(b["x"] - a["x"], b["y"] - a["y"])
			var dist := diff.length()
			if dist < min_sep:
				var push_dir := diff / dist if dist > 0.001 else Vector2(1.0, 0.0)
				var half_push := (min_sep - dist) * 0.5
				a["x"] = clampf(a["x"] - push_dir.x * half_push, PLAYER_RADIUS, ARENA_W - PLAYER_RADIUS)
				a["y"] = clampf(a["y"] - push_dir.y * half_push, PLAYER_RADIUS, ARENA_H - PLAYER_RADIUS)
				b["x"] = clampf(b["x"] + push_dir.x * half_push, PLAYER_RADIUS, ARENA_W - PLAYER_RADIUS)
				b["y"] = clampf(b["y"] + push_dir.y * half_push, PLAYER_RADIUS, ARENA_H - PLAYER_RADIUS)

	# 3. Coin collection & respawning
	for ci in range(coins.size()):
		var coin: Dictionary = coins[ci]
		var pickup_dist: float = PLAYER_RADIUS + float(coin["r"])
		var pickup_dist_sq: float = pickup_dist * pickup_dist
		var collector_id := 0
		var found := false
		for pid in players:
			var p: Dictionary = players[pid]
			var dsq := Vector2(p["x"] - coin["x"], p["y"] - coin["y"]).length_squared()
			if dsq <= pickup_dist_sq:
				collector_id = pid
				found = true
				break
		if found:
			var collector: Dictionary = players[collector_id]
			var new_score: int = int(collector["score"]) + int(coin["value"])
			collector["score"] = new_score
			if has_humans:
				on_coin_collected.rpc(
					collector_id,
					coin["id"],
					coin["x"],
					coin["y"],
					coin["value"],
					new_score
				)
			if int(coin["value"]) >= 3:
				var gold_msg := "%s grabbed a GOLD coin (+%d)!" % [collector["name"], int(coin["value"])]
				_push_event(gold_msg)
				if has_humans:
					on_system_event.rpc(gold_msg)
			coins[ci] = _make_coin()

	# 4. Broadcast snapshot at server tick rate while humans are present
	if has_humans:
		sync_snapshot.rpc(_build_compact_snapshot())


func _build_compact_snapshot() -> Dictionary:
	var p_arr := []
	for pid in players:
		var p: Dictionary = players[pid]
		p_arr.append([
			p["id"],
			p["name"],
			snappedf(p["x"], 0.1),
			snappedf(p["y"], 0.1),
			snappedf(p["vx"], 0.1),
			snappedf(p["vy"], 0.1),
			p["score"],
			p["color_idx"],
			p["dash_time"] > 0.0,
			p["is_bot"],
		])
	var c_arr := []
	for coin in coins:
		c_arr.append([
			coin["id"],
			snappedf(coin["x"], 0.1),
			snappedf(coin["y"], 0.1),
			coin["value"],
		])
	return {
		"t": tick,
		"p": p_arr,
		"c": c_arr,
	}


func set_room_name(p_name: String = "arena-1") -> String:
	room_name = _sanitize_name(p_name, "arena-1")
	return JSON.stringify({"ok": true, "room": room_name})


func add_bot(bot_name: String = "") -> String:
	var current_bots := _count_bots()
	if current_bots >= MAX_BOTS:
		return JSON.stringify({"ok": false, "error": "Max bots reached", "bot_count": current_bots})

	var bid := next_bot_id
	next_bot_id -= 1
	var fallback := "EdgeBot-%d" % absi(bid)
	var clean := _sanitize_name(bot_name, fallback)
	players[bid] = _make_player(bid, clean, true)
	var msg := "%s entered the arena" % clean
	_push_event(msg)
	if _has_human_peers():
		on_system_event.rpc(msg)
		sync_snapshot.rpc(_build_compact_snapshot())
	return JSON.stringify({"ok": true, "id": bid, "bot_count": _count_bots()})


func clear_bots() -> String:
	var removed := 0
	for pid in players.keys():
		if players[pid]["is_bot"]:
			players.erase(pid)
			removed += 1
	if removed > 0:
		var msg := "Cleared %d bot(s)" % removed
		_push_event(msg)
		if _has_human_peers():
			on_system_event.rpc(msg)
			sync_snapshot.rpc(_build_compact_snapshot())
	return JSON.stringify({"ok": true, "removed": removed, "bot_count": _count_bots()})


func reset_arena() -> String:
	for pid in players:
		players[pid]["score"] = 0
	_spawn_initial_coins()
	var msg := "Arena scores reset"
	_push_event(msg)
	if _has_human_peers():
		on_system_event.rpc(msg)
		sync_snapshot.rpc(_build_compact_snapshot())
	return JSON.stringify({"ok": true, "tick": tick})


func get_state_json() -> String:
	var sorted_players := []
	for pid in players:
		var p: Dictionary = players[pid]
		sorted_players.append({
			"id": p["id"],
			"name": p["name"],
			"x": snappedf(p["x"], 0.1),
			"y": snappedf(p["y"], 0.1),
			"vx": snappedf(p["vx"], 0.1),
			"vy": snappedf(p["vy"], 0.1),
			"score": p["score"],
			"color_idx": p["color_idx"],
			"dashing": p["dash_time"] > 0.0,
			"is_bot": p["is_bot"],
		})
	sorted_players.sort_custom(func(a, b):
		if a["score"] != b["score"]:
			return a["score"] > b["score"]
		return a["id"] < b["id"]
	)

	var coin_list := []
	for coin in coins:
		coin_list.append({
			"id": coin["id"],
			"x": snappedf(coin["x"], 0.1),
			"y": snappedf(coin["y"], 0.1),
			"value": coin["value"],
		})

	return JSON.stringify({
		"room": room_name,
		"tick": tick,
		"arena": {"w": ARENA_W, "h": ARENA_H},
		"players": sorted_players,
		"coins": coin_list,
		"events": recent_events,
		"human_count": _count_humans(),
		"bot_count": _count_bots(),
	})
