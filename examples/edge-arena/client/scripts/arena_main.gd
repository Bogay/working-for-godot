extends Node2D

const ARENA_ORIGIN := Vector2(16.0, 70.0)
const ARENA_W := 800.0
const ARENA_H := 500.0
const PLAYER_RADIUS := 16.0

const PALETTE := [
	Color("#38bdf8"),
	Color("#34d399"),
	Color("#f472b6"),
	Color("#a78bfa"),
	Color("#fb7185"),
	Color("#22d3ee"),
	Color("#facc15"),
	Color("#fb923c"),
]

# Router & Pinia-style reactive store
var router: UiRouter
var store: EdgeArenaStore

# Local transient form inputs (kept isolated from authoritative server state)
var lobby_url_edit: LineEdit
var lobby_room_edit: LineEdit
var lobby_name_edit: LineEdit

# High-frequency gameplay state (60 Hz draw/interpolation stays out of ReactiveVar)
var is_connected_to_server: bool = false
var is_connecting: bool = false
var my_peer_id: int = 0
var server_tick: int = 0

var players: Dictionary = {} # id -> { id, name, x, y, draw_x, draw_y, vx, vy, score, color_idx, dashing, is_bot }
var coins: Array = []        # [{ id, x, y, value }]
var bursts: Array = []       # [{ x, y, value, age }]

var input_accum: float = 0.0
var ping_accum: float = 0.0
var was_dash_pressed: bool = false
var dash_queued: bool = false
var pulse_time: float = 0.0

# CLI / headless autotest flags
var cli_url_override: String = ""
var auto_connect: bool = false
var autotest_target_coins: int = 0
var autotest_elapsed: float = 0.0
var pong_received: bool = false
var saw_other_peer: bool = false
var local_coins_collected: int = 0
var autotest_finished: bool = false


func _ready() -> void:
	_setup_router_and_store()
	_parse_cli_args()
	_configure_web_defaults()

	var mp := multiplayer
	mp.connected_to_server.connect(_on_connected_to_server)
	mp.connection_failed.connect(_on_connection_failed)
	mp.server_disconnected.connect(_on_server_disconnected)
	mp.peer_connected.connect(_on_peer_connected)
	mp.peer_disconnected.connect(_on_peer_disconnected)

	var initial_target: Variant = "/"
	if auto_connect:
		initial_target = ArenaRoomLocation.of(String(store.room_name.value), String(store.player_name.value))

	var started := router.start(initial_target)
	if started != null and started.location is ArenaRoomLocation:
		var loc := started.location as ArenaRoomLocation
		store.room_name.value = loc.id
		store.player_name.value = loc.name
		_start_connect()

	queue_redraw()


func _setup_router_and_store() -> void:
	var hud := CanvasLayer.new()
	add_child(hud)

	router = UiRouter.new()
	router.set_anchors_preset(Control.PRESET_FULL_RECT)
	router.mouse_filter = Control.MOUSE_FILTER_IGNORE
	router.use_web_history(WebHistoryAdapter.Mode.HASH)
	hud.add_child(router)

	store = router.use_store(EdgeArenaStore) as EdgeArenaStore

	router.register_builder("/", _build_lobby_view)
	router.register_builder(ArenaRoomLocation, _build_room_hud)


func _parse_cli_args() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--url="):
			cli_url_override = arg.substr("--url=".length()).strip_edges()
			var room_idx := cli_url_override.find("/room/")
			if room_idx != -1:
				store.server_url.value = cli_url_override.substr(0, room_idx)
				store.room_name.value = cli_url_override.substr(room_idx + "/room/".length())
			else:
				store.server_url.value = cli_url_override
		elif arg.begins_with("--room="):
			store.room_name.value = arg.substr("--room=".length()).strip_edges()
		elif arg.begins_with("--name="):
			store.player_name.value = arg.substr("--name=".length()).strip_edges()
		elif arg == "--auto-connect":
			auto_connect = true
		elif arg.begins_with("--autotest-coins="):
			autotest_target_coins = maxi(1, int(arg.substr("--autotest-coins=".length())))
			auto_connect = true


func _configure_web_defaults() -> void:
	if not OS.has_feature("web"):
		return
	randomize()
	var ws_origin := String(JavaScriptBridge.eval("(location.protocol === 'https:' ? 'wss://' : 'ws://') + location.host"))
	if not ws_origin.is_empty():
		store.server_url.value = ws_origin
	var q_room := String(JavaScriptBridge.eval("new URLSearchParams(location.search).get('room') || ''")).strip_edges()
	if not q_room.is_empty():
		store.room_name.value = q_room
	var q_name := String(JavaScriptBridge.eval("new URLSearchParams(location.search).get('name') || ''")).strip_edges()
	if not q_name.is_empty():
		store.player_name.value = q_name
	elif String(store.player_name.value) == "Player":
		store.player_name.value = "WebPlayer-%d" % randi_range(10, 99)
	auto_connect = true


# === Declarative Route Views (built with Ui.* + UiIsland + EdgeArenaStore) ===

func _build_lobby_view(_route: UiRoute) -> Node:
	return Ui.backdrop(Color(0.035, 0.051, 0.086, 0.96)).child(
		Ui.center().full_rect().child(
			Ui.panel().min_size(420, 260).child(
				Ui.margin(24, 20).child(
					Ui.vbox(12).children([
						Ui.label("Edge Arena").font_size(24),
						Ui.label("Cloudflare Workers + Godot 4 UI Router").font_color(Color("#94a3b8")),
						Ui.hsep(),
						Ui.hbox(8).children([
							Ui.label("Server:").min_size(70, 0),
							Ui.input(String(store.server_url.value), "ws://127.0.0.1:8787").expand_h().tap(_bind_lobby_url),
						]),
						Ui.hbox(8).children([
							Ui.label("Room:").min_size(70, 0),
							Ui.input(String(store.room_name.value), "arena-1").expand_h().tap(_bind_lobby_room),
						]),
						Ui.hbox(8).children([
							Ui.label("Name:").min_size(70, 0),
							Ui.input(String(store.player_name.value), "Player").expand_h().tap(_bind_lobby_name),
						]),
						Ui.hbox(10).align_end().children([
							Ui.button("Join Arena").on_pressed(_on_join_from_lobby),
						]),
					])
				)
			)
		)
	).build()


func _bind_lobby_url(n: Control) -> void:
	lobby_url_edit = n as LineEdit


func _bind_lobby_room(n: Control) -> void:
	lobby_room_edit = n as LineEdit


func _bind_lobby_name(n: Control) -> void:
	lobby_name_edit = n as LineEdit


func _on_join_from_lobby() -> void:
	if lobby_url_edit and is_instance_valid(lobby_url_edit):
		var u := lobby_url_edit.text.strip_edges()
		if not u.is_empty():
			store.server_url.value = u
	var r := lobby_room_edit.text.strip_edges() if (lobby_room_edit and is_instance_valid(lobby_room_edit)) else String(store.room_name.value)
	var p := lobby_name_edit.text.strip_edges() if (lobby_name_edit and is_instance_valid(lobby_name_edit)) else String(store.player_name.value)
	var loc := ArenaRoomLocation.of(r, p)
	store.room_name.value = loc.id
	store.player_name.value = loc.name
	router.push(loc)
	_start_connect()


func _build_room_hud(route: UiRoute) -> Node:
	var loc := route.location as ArenaRoomLocation
	var room_id := loc.id if loc != null else String(store.room_name.value)
	var pname := loc.name if loc != null else String(store.player_name.value)

	var hud_root := Control.new()
	hud_root.set_anchors_preset(Control.PRESET_FULL_RECT)
	hud_root.mouse_filter = Control.MOUSE_FILTER_IGNORE

	var top_panel := Ui.panel().child(
		Ui.margin(10, 6).child(
			Ui.hbox(10).children([
				Ui.label("Room: %s" % room_id),
				Ui.vsep(),
				Ui.label("Player: %s" % pname),
				Ui.vsep(),
				Ui.button().bind_text(store.connect_btn_text).on_pressed(_on_connect_button_pressed),
				Ui.button("Leave Room").on_pressed(_on_leave_room_pressed.bind(room_id)),
				Ui.label().expand_h().text_align(HORIZONTAL_ALIGNMENT_RIGHT).bind_text(store.connection_status),
			])
		)
	).build()
	top_panel.position = Vector2(16, 12)
	top_panel.size = Vector2(1028, 46)
	hud_root.add_child(top_panel)

	var sidebar := SidebarIsland.new(store)
	hud_root.add_child(sidebar)

	var hint_lbl := Ui.label("Controls: WASD / Arrow Keys to move   |   Space / Shift to Dash   |   Gold coin = +3 pts").build()
	hint_lbl.position = Vector2(16, 582)
	hud_root.add_child(hint_lbl)

	return hud_root


func _on_connect_button_pressed() -> void:
	if is_connected_to_server or is_connecting:
		_disconnect_from_server()
	else:
		_start_connect()


func _on_leave_room_pressed(room_id: String) -> void:
	var ok: bool = await ArenaConfirmRoute.ask(router, "Leave room '%s' and return to Lobby?" % room_id)
	if not is_instance_valid(self) or not ok:
		return
	_disconnect_from_server()
	if router.get_stack_depth() > 1:
		router.pop()
	else:
		router.replace("/")


# === Fixed @rpc Transport Bridge ===

func _build_ws_room_url() -> String:
	var base := String(store.server_url.value).strip_edges()
	var room := String(store.room_name.value).strip_edges()
	if room.is_empty():
		room = "arena-1"
	if not cli_url_override.is_empty() and cli_url_override.contains("/room/"):
		return cli_url_override
	while base.ends_with("/"):
		base = base.substr(0, base.length() - 1)
	if base.contains("/room/"):
		return base
	return "%s/room/%s" % [base, room]


func _start_connect() -> void:
	_disconnect_from_server()

	var pname := String(store.player_name.value).strip_edges()
	if pname.is_empty():
		pname = "Player"
		store.player_name.value = pname

	var target_url := _build_ws_room_url()
	var peer := WebSocketMultiplayerPeer.new()
	var err := OK
	if target_url.begins_with("wss://"):
		err = peer.create_client(target_url, TLSOptions.client())
	else:
		err = peer.create_client(target_url)

	if err != OK:
		store.push_event("Connect error (%d) for %s" % [err, target_url])
		if autotest_target_coins > 0:
			_autotest_fail("create_client failed with %d" % err)
		return

	multiplayer.multiplayer_peer = peer
	is_connecting = true
	store.is_connecting.value = true
	store.connection_status.value = "Connecting..."
	print("[arena_client] connecting to ", target_url, " as ", pname)


func _disconnect_from_server() -> void:
	is_connecting = false
	is_connected_to_server = false
	my_peer_id = 0
	if multiplayer.multiplayer_peer != null:
		multiplayer.multiplayer_peer.close()
		multiplayer.multiplayer_peer = null
	players.clear()
	coins.clear()
	store.reset_connection_state()
	queue_redraw()


# === @rpc contract (must match arena_server.gd in name, order, and annotations) ===

@rpc("any_peer", "call_remote", "reliable")
func join_arena(p_player_name: String) -> void:
	pass


@rpc("any_peer", "call_remote", "unreliable_ordered")
func submit_input(dx: float, dy: float, dash: bool) -> void:
	pass


@rpc("any_peer", "call_remote", "reliable")
func ping_server(client_msec: int) -> void:
	pass


@rpc("authority", "call_remote", "reliable")
func pong_client(client_msec: int, p_server_tick: int) -> void:
	var rtt := maxi(0, Time.get_ticks_msec() - client_msec)
	server_tick = maxi(server_tick, p_server_tick)
	store.ping_ms.value = rtt
	store.server_tick.value = server_tick
	pong_received = true
	_check_autotest_done()


@rpc("authority", "call_remote", "unreliable_ordered")
func sync_snapshot(snapshot: Dictionary) -> void:
	var t := int(snapshot.get("t", 0))
	if t < server_tick:
		return
	server_tick = t
	store.server_tick.value = t

	var new_players: Dictionary = {}
	var p_list: Array = snapshot.get("p", [])
	for item in p_list:
		var pid := int(item[0])
		if pid != my_peer_id and not bool(item[9]):
			saw_other_peer = true
		var prev_draw_x := float(item[2])
		var prev_draw_y := float(item[3])
		if players.has(pid):
			prev_draw_x = players[pid]["draw_x"]
			prev_draw_y = players[pid]["draw_y"]
		new_players[pid] = {
			"id": pid,
			"name": String(item[1]),
			"x": float(item[2]),
			"y": float(item[3]),
			"draw_x": prev_draw_x,
			"draw_y": prev_draw_y,
			"vx": float(item[4]),
			"vy": float(item[5]),
			"score": int(item[6]),
			"color_idx": int(item[7]),
			"dashing": bool(item[8]),
			"is_bot": bool(item[9]),
		}
	players = new_players

	var new_coins := []
	for item in snapshot.get("c", []):
		new_coins.append({
			"id": int(item[0]),
			"x": float(item[1]),
			"y": float(item[2]),
			"value": int(item[3]),
		})
	coins = new_coins

	store.update_leaderboard(players, my_peer_id)
	_check_autotest_done()


@rpc("authority", "call_remote", "reliable")
func on_coin_collected(peer_id: int, coin_id: int, x: float, y: float, value: int, new_score: int) -> void:
	bursts.append({"x": x, "y": y, "value": value, "age": 0.0})
	if players.has(peer_id):
		players[peer_id]["score"] = new_score
	if peer_id == my_peer_id:
		local_coins_collected += 1
	store.update_leaderboard(players, my_peer_id)
	_check_autotest_done()


@rpc("authority", "call_remote", "reliable")
func on_system_event(message: String) -> void:
	store.push_event(message)


# === Multiplayer signals ===

func _on_connected_to_server() -> void:
	is_connecting = false
	is_connected_to_server = true
	my_peer_id = multiplayer.get_unique_id()
	var pname := String(store.player_name.value)

	store.is_connecting.value = false
	store.is_connected.value = true
	store.my_peer_id.value = my_peer_id
	store.connection_status.value = "Connected (#%d)" % my_peer_id
	store.push_event("Connected as #%d (%s)" % [my_peer_id, pname])
	print("[arena_client] CONNECTED id=", my_peer_id, " name=", pname)

	join_arena.rpc_id(1, pname)
	ping_server.rpc_id(1, Time.get_ticks_msec())


func _on_connection_failed() -> void:
	is_connecting = false
	is_connected_to_server = false
	store.is_connecting.value = false
	store.is_connected.value = false
	store.connection_status.value = "Connection Failed"
	store.push_event("Connection failed")
	if autotest_target_coins > 0:
		_autotest_fail("connection_failed")


func _on_server_disconnected() -> void:
	var was_autotest := autotest_target_coins > 0 and not autotest_finished
	_disconnect_from_server()
	store.push_event("Disconnected from server")
	if was_autotest:
		_autotest_fail("server_disconnected unexpectedly")


func _on_peer_connected(id: int) -> void:
	if id != 1:
		saw_other_peer = true
		_check_autotest_done()


func _on_peer_disconnected(id: int) -> void:
	players.erase(id)
	store.update_leaderboard(players, my_peer_id)


# === Process, Input & Autotest AI ===

func _process(delta: float) -> void:
	pulse_time += delta

	if autotest_target_coins > 0 and not autotest_finished:
		autotest_elapsed += delta
		if autotest_elapsed >= 20.0:
			_autotest_fail(
				"Timeout (connected=%s pong=%s other_peer=%s coins_collected=%d/%d)"
				% [is_connected_to_server, pong_received, saw_other_peer, local_coins_collected, autotest_target_coins]
			)
			return

	var blend := clampf(delta * 16.0, 0.0, 1.0)
	for pid in players:
		var p: Dictionary = players[pid]
		p["draw_x"] = lerpf(p["draw_x"], p["x"], blend)
		p["draw_y"] = lerpf(p["draw_y"], p["y"], blend)

	for i in range(bursts.size() - 1, -1, -1):
		bursts[i]["age"] += delta / 0.42
		if bursts[i]["age"] >= 1.0:
			bursts.remove_at(i)

	if is_connected_to_server:
		var dash_now := _is_dash_down()
		if dash_now and not was_dash_pressed:
			dash_queued = true
		was_dash_pressed = dash_now

		input_accum += delta
		if input_accum >= 0.05:
			input_accum = fmod(input_accum, 0.05)
			var move := _compute_move_vector()
			submit_input.rpc_id(1, move.x, move.y, dash_queued)
			dash_queued = false

		ping_accum += delta
		if ping_accum >= 1.0:
			ping_accum = 0.0
			ping_server.rpc_id(1, Time.get_ticks_msec())

	if not DisplayServer.get_name().contains("headless"):
		queue_redraw()


func _is_gameplay_input_blocked() -> bool:
	if router != null and router.get_current_route() is ValueRoute:
		return true
	var focus := get_viewport().gui_get_focus_owner()
	return focus is LineEdit or focus is TextEdit


func _is_dash_down() -> bool:
	if _is_gameplay_input_blocked():
		return false
	return Input.is_physical_key_pressed(KEY_SPACE) or Input.is_physical_key_pressed(KEY_SHIFT)


func _compute_move_vector() -> Vector2:
	if autotest_target_coins > 0 and players.has(my_peer_id) and not coins.is_empty():
		var me: Dictionary = players[my_peer_id]
		var my_pos := Vector2(me["x"], me["y"])
		var best_coin: Dictionary = coins[0]
		var best_dist := INF
		for c in coins:
			var d := Vector2(c["x"] - my_pos.x, c["y"] - my_pos.y).length()
			if d < best_dist:
				best_dist = d
				best_coin = c
		var dir := Vector2(best_coin["x"] - my_pos.x, best_coin["y"] - my_pos.y)
		if best_dist > 90.0:
			dash_queued = true
		return dir.normalized() if dir.length_squared() > 1.0 else Vector2.ZERO

	if _is_gameplay_input_blocked():
		return Vector2.ZERO

	var dx := 0.0
	var dy := 0.0
	if Input.is_physical_key_pressed(KEY_A) or Input.is_physical_key_pressed(KEY_LEFT):
		dx -= 1.0
	if Input.is_physical_key_pressed(KEY_D) or Input.is_physical_key_pressed(KEY_RIGHT):
		dx += 1.0
	if Input.is_physical_key_pressed(KEY_W) or Input.is_physical_key_pressed(KEY_UP):
		dy -= 1.0
	if Input.is_physical_key_pressed(KEY_S) or Input.is_physical_key_pressed(KEY_DOWN):
		dy += 1.0
	var v := Vector2(dx, dy)
	return v.normalized() if v.length_squared() > 1.0 else v


func _check_autotest_done() -> void:
	if autotest_target_coins <= 0 or autotest_finished:
		return
	if pong_received and saw_other_peer and local_coins_collected >= autotest_target_coins:
		autotest_finished = true
		print("ARENA_CLIENT_PASS name=", String(store.player_name.value), " coins=", local_coins_collected)
		get_tree().quit(0)


func _autotest_fail(reason: String) -> void:
	if autotest_finished:
		return
	autotest_finished = true
	printerr("ERROR: [", String(store.player_name.value), "] ", reason)
	get_tree().quit(1)


# === Rendering ===

func _draw() -> void:
	var arena_rect := Rect2(ARENA_ORIGIN, Vector2(ARENA_W, ARENA_H))
	draw_rect(arena_rect, Color("#080d18"), true)
	draw_rect(arena_rect, Color("#25334d"), false, 2.0)

	var grid_col := Color(0.22, 0.74, 0.97, 0.09)
	for gx in range(40, int(ARENA_W), 40):
		draw_line(
			ARENA_ORIGIN + Vector2(gx, 0),
			ARENA_ORIGIN + Vector2(gx, ARENA_H),
			grid_col,
			1.0
		)
	for gy in range(40, int(ARENA_H), 40):
		draw_line(
			ARENA_ORIGIN + Vector2(0, gy),
			ARENA_ORIGIN + Vector2(ARENA_W, gy),
			grid_col,
			1.0
		)

	for b in bursts:
		var pos := ARENA_ORIGIN + Vector2(b["x"], b["y"])
		var alpha := 1.0 - float(b["age"])
		var col := Color(0.98, 0.75, 0.14, alpha) if int(b["value"]) > 1 else Color(0.2, 0.83, 0.6, alpha)
		draw_arc(pos, 10.0 + float(b["age"]) * 26.0, 0.0, TAU, 24, col, 2.5)

	for coin in coins:
		var pos := ARENA_ORIGIN + Vector2(coin["x"], coin["y"])
		var is_gold := int(coin["value"]) > 1
		var pulse := 1.0 + sin(pulse_time * 6.0 + float(coin["id"])) * 0.14
		var r := (13.0 if is_gold else 10.0) * pulse
		var glow := Color(0.98, 0.75, 0.14, 0.18) if is_gold else Color(0.2, 0.83, 0.6, 0.15)
		var fill := Color("#fbbf24") if is_gold else Color("#34d399")
		var rim := Color("#fef08a") if is_gold else Color("#a7f3d0")
		draw_circle(pos, r + 4.0, glow)
		draw_circle(pos, r, fill)
		draw_arc(pos, r, 0.0, TAU, 24, rim, 2.0)

	var font := ThemeDB.fallback_font
	for pid in players:
		var p: Dictionary = players[pid]
		var pos := ARENA_ORIGIN + Vector2(p["draw_x"], p["draw_y"])
		var col: Color = PALETTE[int(p["color_idx"]) % PALETTE.size()]

		if bool(p["dashing"]):
			draw_arc(pos, 25.0, 0.0, TAU, 28, Color(1, 1, 1, 0.7), 2.5)
		if int(p["id"]) == my_peer_id:
			draw_arc(pos, 21.0, 0.0, TAU, 28, Color(0.22, 0.74, 0.97, 0.85), 2.0)

		draw_circle(pos, PLAYER_RADIUS, col)
		var border_col := Color("#fde68a") if bool(p["is_bot"]) else Color.WHITE
		draw_arc(pos, PLAYER_RADIUS, 0.0, TAU, 28, border_col, 2.5)

		if font:
			var label_text := "%s (%d)" % [p["name"], p["score"]]
			var str_size := font.get_string_size(label_text, HORIZONTAL_ALIGNMENT_CENTER, -1, 13)
			draw_string(
				font,
				pos + Vector2(-str_size.x * 0.5, -22.0),
				label_text,
				HORIZONTAL_ALIGNMENT_LEFT,
				-1,
				13,
				Color("#e2e8f0")
			)
