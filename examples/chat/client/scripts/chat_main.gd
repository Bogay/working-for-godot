extends Node

var router: UiRouter
var store: ChatStore

var lobby_url_edit: LineEdit
var lobby_room_edit: LineEdit
var lobby_name_edit: LineEdit
var lobby_login_http: HTTPRequest

var _active_ws_url: String = ""
var _pending_join_after_connect: bool = false

# CLI / headless autotest flags
var cli_url_override: String = ""
var auto_connect: bool = false
var autotest_send: String = ""
var autotest_expect: String = ""
var autotest_typing: bool = false
var autotest_timeout: float = 15.0
var autotest_elapsed: float = 0.0
var autotest_sent: bool = false
var autotest_matched: bool = false
var autotest_done: bool = false
var saw_verified_badge: bool = false
var saw_history_count: int = 0


func _ready() -> void:
	_setup_router_and_store()
	_parse_cli_args()
	_configure_web_defaults()

	var mp := multiplayer
	mp.connected_to_server.connect(_on_connected_to_server)
	mp.connection_failed.connect(_on_connection_failed)
	mp.server_disconnected.connect(_on_server_disconnected)

	var initial_target: Variant = "/"
	if auto_connect:
		initial_target = ChatRoomLocation.of(String(store.room_name.value), String(store.username.value))

	var started := router.start(initial_target)
	if started != null and started.location is ChatRoomLocation:
		var loc := started.location as ChatRoomLocation
		_enter_room_location(loc)


func _process(delta: float) -> void:
	if not autotest_expect.is_empty() or not autotest_send.is_empty():
		if not autotest_done:
			autotest_elapsed += delta
			if autotest_elapsed >= autotest_timeout:
				push_error("Autotest timed out after %.1fs (sent=%s matched=%s)" % [autotest_timeout, str(autotest_sent), str(autotest_matched)])
				autotest_done = true
				get_tree().quit(2)


func _setup_router_and_store() -> void:
	var hud := CanvasLayer.new()
	add_child(hud)

	router = UiRouter.new()
	router.set_anchors_preset(Control.PRESET_FULL_RECT)
	router.use_web_history(WebHistoryAdapter.Mode.HASH)
	hud.add_child(router)

	store = router.use_store(ChatStore) as ChatStore

	router.register_builder("/", _build_lobby_view)
	router.register_builder(ChatRoomLocation, _build_room_view)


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
			store.username.value = arg.substr("--name=".length()).strip_edges()
		elif arg.begins_with("--token="):
			store.auth_token.value = arg.substr("--token=".length()).strip_edges()
		elif arg == "--auto-connect":
			auto_connect = true
		elif arg.begins_with("--autotest-send="):
			autotest_send = arg.substr("--autotest-send=".length())
			auto_connect = true
		elif arg.begins_with("--autotest-expect="):
			autotest_expect = arg.substr("--autotest-expect=".length())
			auto_connect = true
		elif arg == "--autotest-typing":
			autotest_typing = true
			auto_connect = true
		elif arg.begins_with("--autotest-timeout="):
			autotest_timeout = maxf(2.0, float(arg.substr("--autotest-timeout=".length())))


func _configure_web_defaults() -> void:
	if not OS.has_feature("web"):
		return
	var origin: Variant = JavaScriptBridge.eval("window.location.origin", true)
	if origin is String and not (origin as String).is_empty():
		var origin_str := origin as String
		if origin_str.begins_with("https://"):
			store.server_url.value = "wss://" + origin_str.substr("https://".length())
		elif origin_str.begins_with("http://"):
			store.server_url.value = "ws://" + origin_str.substr("http://".length())


# ---------------------------------------------------------------------------
# Styling helper
# ---------------------------------------------------------------------------

func _make_panel_styler(bg_col: Color, radius: int = 10, border_col: Color = Color.TRANSPARENT) -> Callable:
	return func(node: Control) -> void:
		var sb := StyleBoxFlat.new()
		sb.bg_color = bg_col
		sb.set_corner_radius_all(radius)
		if border_col.a > 0.0:
			sb.border_color = border_col
			sb.set_border_width_all(1)
		node.add_theme_stylebox_override("panel", sb)


# ---------------------------------------------------------------------------
# Views
# ---------------------------------------------------------------------------

func _build_lobby_view(_route: UiRoute) -> Control:
	lobby_url_edit = Ui.input(String(store.server_url.value), "ws://127.0.0.1:8787") \
		.expand_h() \
		.build() as LineEdit

	lobby_room_edit = Ui.input(String(store.room_name.value), "lobby") \
		.expand_h() \
		.build() as LineEdit

	lobby_name_edit = Ui.input(String(store.username.value), "Display name (e.g. Alice)") \
		.expand_h() \
		.on_text_submitted(_on_lobby_name_submitted) \
		.build() as LineEdit

	return Ui.rect(Color("#0b1120")) \
		.full_rect() \
		.child(
			Ui.center().full_rect().child(
				Ui.panel()
					.min_size(480, 0)
					.tap(_make_panel_styler(Color("#111827"), 14, Color("#25334d")))
					.child(
						Ui.margin(24).child(
							Ui.vbox(14).children([
								Ui.label("Workers Chat (GDScript)").font_size(24).font_color(Color("#f8fafc")),
								Ui.label("Full-stack Godot 4 + Cloudflare Durable Objects (event-driven, shared DataClass, JWT edge auth).")
									.font_size(13)
									.font_color(Color("#94a3b8"))
									.autowrap(TextServer.AUTOWRAP_WORD_SMART),
								Ui.label("Server URL").font_size(12).font_color(Color("#94a3b8")),
								lobby_url_edit,
								Ui.label("Room").font_size(12).font_color(Color("#94a3b8")),
								Ui.hbox(8).children([
									lobby_room_edit,
									Ui.button("#lobby").on_pressed(_set_room_preset.bind("lobby")),
									Ui.button("#general").on_pressed(_set_room_preset.bind("general")),
									Ui.button("#godot").on_pressed(_set_room_preset.bind("godot")),
								]),
								Ui.label("Display Name").font_size(12).font_color(Color("#94a3b8")),
								lobby_name_edit,
								Ui.label("")
									.font_size(12)
									.font_color(Color("#f87171"))
									.bind_text(store.error_banner)
									.bind_visible(store.error_banner, func(v: Variant) -> bool: return not String(v).is_empty()),
								Ui.hbox(10).children([
									Ui.button("Join as Guest").expand_h().on_pressed(_on_join_guest_pressed),
									Ui.button("Sign In (JWT) & Join").expand_h().on_pressed(_on_join_verified_pressed),
								]),
							])
						)
					)
			)
		) \
		.build()


func _build_room_view(route: UiRoute) -> Control:
	var feed := MessageFeedIsland.new()
	feed.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	feed.size_flags_vertical = Control.SIZE_EXPAND_FILL

	var roster := RosterIsland.new()
	roster.custom_minimum_size = Vector2(220, 0)
	roster.size_flags_vertical = Control.SIZE_EXPAND_FILL

	var composer := ComposerIsland.new()
	composer.custom_minimum_size = Vector2(0, 64)
	composer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	composer.intent_emitted.connect(_on_composer_intent)

	var root: Control = Ui.rect(Color("#090e1a")) \
		.full_rect() \
		.child(
			Ui.margin(14).full_rect().child(
				Ui.vbox(12).expand().children([
					Ui.panel()
						.tap(_make_panel_styler(Color("#0f172a"), 10, Color("#1e293b")))
						.child(
							Ui.margin(10).child(
								Ui.hbox(10).children([
									Ui.label("#%s" % String(store.room_name.value))
										.font_size(18)
										.font_color(Color("#f8fafc"))
										.bind_text(store.room_name, func(v: Variant) -> String: return "#%s" % String(v)),
									Ui.label("Disconnected")
										.font_size(12)
										.font_color(Color("#38bdf8"))
										.bind_text(store.status),
									Ui.label("")
										.font_size(12)
										.font_color(Color("#34d399"))
										.bind_text(store.verified, func(v: Variant) -> String: return "✓ JWT Verified" if bool(v) else "Guest"),
									Ui.spacer(),
									Ui.button("Rename").on_pressed(_on_rename_pressed),
									Ui.button("Leave").on_pressed(_on_leave_pressed),
								])
							)
						),
					Ui.label("")
						.font_size(12)
						.font_color(Color("#f87171"))
						.bind_text(store.error_banner)
						.bind_visible(store.error_banner, func(v: Variant) -> bool: return not String(v).is_empty()),
					Ui.hbox(12).expand().children([
						feed,
						roster,
					]),
					composer,
				])
			)
		) \
		.build()

	feed.hydrate({ "messages": store.messages.value, "username": store.username.value })
	roster.hydrate({ "members": store.members.value, "my_peer_id": store.my_peer_id.value, "version": int(store.roster_version.value) })
	composer.hydrate({ "connected": store.connected.value, "typing_summary": store.typing_summary.value })

	var sync_feed := func(_v: Variant = null) -> void:
		feed.sync_remote({
			"messages": store.messages.value,
			"username": store.username.value,
		})

	var sync_roster := func(_v: Variant = null) -> void:
		roster.sync_remote({
			"members": store.members.value,
			"my_peer_id": store.my_peer_id.value,
			"version": int(store.roster_version.value),
		})

	var sync_composer := func(_v: Variant = null) -> void:
		composer.sync_remote({
			"connected": store.connected.value,
			"typing_summary": store.typing_summary.value,
		})

	store.messages.bind_effect(sync_feed, feed, false)
	store.username.bind_effect(sync_feed, feed, false)
	store.members.bind_effect(sync_roster, roster, false)
	store.my_peer_id.bind_effect(sync_roster, roster, false)
	store.connected.bind_effect(sync_composer, composer, false)
	store.typing_summary.bind_effect(sync_composer, composer, false)

	if route != null and route.location is ChatRoomLocation:
		var loc := route.location as ChatRoomLocation
		if not loc.id.is_empty():
			store.room_name.value = loc.id

	return root


# ---------------------------------------------------------------------------
# Lobby & Room Navigation
# ---------------------------------------------------------------------------

func _set_room_preset(preset: String) -> void:
	if lobby_room_edit != null:
		lobby_room_edit.text = preset


func _on_lobby_name_submitted(_text: String) -> void:
	_on_join_guest_pressed()


func _capture_lobby_inputs() -> bool:
	var url := lobby_url_edit.text.strip_edges() if lobby_url_edit != null else String(store.server_url.value)
	var room := lobby_room_edit.text.strip_edges() if lobby_room_edit != null else String(store.room_name.value)
	var name_str := lobby_name_edit.text.strip_edges() if lobby_name_edit != null else String(store.username.value)
	if room.is_empty():
		room = "lobby"
	store.server_url.value = url
	store.room_name.value = room
	store.username.value = name_str
	store.error_banner.value = ""
	return true


func _on_join_guest_pressed() -> void:
	_capture_lobby_inputs()
	store.auth_token.value = ""
	var loc := ChatRoomLocation.of(String(store.room_name.value), String(store.username.value))
	router.push(loc)
	_enter_room_location(loc)


func _on_join_verified_pressed() -> void:
	_capture_lobby_inputs()
	var name_str := String(store.username.value).strip_edges()
	if name_str.is_empty():
		store.error_banner.value = "Enter a display name to sign in with JWT."
		return

	var http_base := _ws_to_http_url(String(store.server_url.value))
	if lobby_login_http == null:
		lobby_login_http = HTTPRequest.new()
		add_child(lobby_login_http)
		lobby_login_http.request_completed.connect(_on_login_completed)

	store.error_banner.value = ""
	var err := lobby_login_http.request(
		"%s/api/login" % http_base,
		PackedStringArray(["Content-Type: application/json"]),
		HTTPClient.METHOD_POST,
		JSON.stringify({ "name": name_str })
	)
	if err != OK:
		store.error_banner.value = "Login request failed (code %d)" % err


func _on_login_completed(_result: int, response_code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	var text := body.get_string_from_utf8()
	var parsed: Variant = JSON.parse_string(text)
	if response_code != 200 or not (parsed is Dictionary) or not bool((parsed as Dictionary).get("ok", false)):
		store.error_banner.value = "JWT sign-in failed (HTTP %d)" % response_code
		return
	var data := parsed as Dictionary
	store.auth_token.value = String(data.get("token", ""))
	store.username.value = String(data.get("name", store.username.value))
	var loc := ChatRoomLocation.of(String(store.room_name.value), String(store.username.value))
	router.push(loc)
	_enter_room_location(loc)


func _enter_room_location(loc: ChatRoomLocation) -> void:
	store.room_name.value = loc.id if not loc.id.is_empty() else "lobby"
	if not loc.name.is_empty():
		store.username.value = loc.name

	if String(store.username.value).strip_edges().is_empty():
		_prompt_username_and_connect()
	else:
		_connect_to_room()


func _prompt_username_and_connect() -> void:
	var chosen := await UsernameRoute.ask(router, "Join #%s" % String(store.room_name.value), String(store.username.value))
	if chosen.is_empty():
		router.pop()
		return
	store.username.value = chosen
	_connect_to_room()


func _on_rename_pressed() -> void:
	if bool(store.verified.value):
		store.error_banner.value = "Verified JWT accounts keep their signed username."
		return
	var chosen := await UsernameRoute.ask(router, "Change Display Name", String(store.username.value))
	if chosen.is_empty():
		return
	store.username.value = chosen
	if bool(store.connected.value):
		rpc_id(1, "client_join", chosen)


func _on_leave_pressed() -> void:
	_disconnect_from_room()
	router.pop()


func _on_composer_intent(intent: StringName, payload: Dictionary) -> void:
	if not bool(store.connected.value):
		return
	if intent == &"send_message":
		var text := String(payload.get("text", "")).strip_edges()
		if not text.is_empty():
			rpc_id(1, "client_send_message", text)
	elif intent == &"set_typing":
		rpc_id(1, "client_set_typing", bool(payload.get("typing", false)))


# ---------------------------------------------------------------------------
# Networking (WebSocketMultiplayerPeer)
# ---------------------------------------------------------------------------

func _connect_to_room() -> void:
	_disconnect_from_room()

	var base := String(store.server_url.value).strip_edges().trim_suffix("/")
	var room := String(store.room_name.value).strip_edges()
	var ws_url := "%s/room/%s" % [base, room]
	var token := String(store.auth_token.value).strip_edges()
	if not token.is_empty():
		ws_url += "?token=%s" % token.uri_encode()

	_active_ws_url = ws_url
	store.status.value = "Connecting..."
	store.error_banner.value = ""

	var peer := WebSocketMultiplayerPeer.new()
	var err := peer.create_client(ws_url)
	if err != OK:
		store.status.value = "Connect failed (%d)" % err
		store.error_banner.value = "Failed to open WebSocket to %s" % ws_url
		return

	multiplayer.multiplayer_peer = peer
	_pending_join_after_connect = true


func _disconnect_from_room() -> void:
	_pending_join_after_connect = false
	if multiplayer.multiplayer_peer != null:
		multiplayer.multiplayer_peer.close()
		multiplayer.multiplayer_peer = null
	store.reset_connection("Disconnected")


func _on_connected_to_server() -> void:
	store.status.value = "Joining #%s..." % String(store.room_name.value)
	if _pending_join_after_connect:
		_pending_join_after_connect = false
		rpc_id(1, "client_join", String(store.username.value))


func _on_connection_failed() -> void:
	store.reset_connection("Connection failed")
	store.error_banner.value = "Could not connect to %s (auth rejected or server offline)." % _active_ws_url
	print("CHAT_CONNECTION_FAILED")
	if not autotest_expect.is_empty() or not autotest_send.is_empty():
		autotest_done = true
		get_tree().quit(3)


func _on_server_disconnected() -> void:
	store.reset_connection("Disconnected by server")


func _ws_to_http_url(ws_url: String) -> String:
	var trimmed := ws_url.strip_edges().trim_suffix("/")
	if trimmed.begins_with("wss://"):
		return "https://" + trimmed.substr("wss://".length())
	if trimmed.begins_with("ws://"):
		return "http://" + trimmed.substr("ws://".length())
	return trimmed


# ---------------------------------------------------------------------------
# @rpc contract (must match src/chat_server.gd in exact order)
# ---------------------------------------------------------------------------

@rpc("any_peer", "reliable")
func client_join(_requested_name: String) -> void:
	pass


@rpc("any_peer", "reliable")
func client_send_message(_text: String) -> void:
	pass


@rpc("any_peer", "reliable")
func client_set_typing(_is_typing: bool) -> void:
	pass


@rpc("authority", "reliable")
func server_welcome(peer_id: int, p_room_name: String, assigned_name: String, p_verified: bool, history_dicts: Array, member_dicts: Array) -> void:
	store.set_welcome(peer_id, p_room_name, assigned_name, p_verified, history_dicts, member_dicts)
	saw_verified_badge = p_verified
	saw_history_count = history_dicts.size()
	print("CHAT_CONNECTED room=%s name=%s verified=%s history=%d" % [p_room_name, assigned_name, str(p_verified), history_dicts.size()])

	for item in (store.messages.value as Array):
		if item is ChatMessage:
			_check_autotest_message(item as ChatMessage)

	if autotest_typing:
		rpc_id(1, "client_set_typing", true)

	if not autotest_send.is_empty() and not autotest_sent:
		autotest_sent = true
		rpc_id(1, "client_send_message", autotest_send)

	_maybe_finish_autotest()


@rpc("authority", "reliable")
func server_message(msg_dict: Dictionary) -> void:
	var msg := store.append_message_dict(msg_dict)
	_check_autotest_message(msg)
	_maybe_finish_autotest()


@rpc("authority", "reliable")
func server_roster(member_dicts: Array, version: int) -> void:
	store.apply_roster(member_dicts, version)


@rpc("authority", "reliable")
func server_error(reason: String) -> void:
	store.error_banner.value = reason
	print("CHAT_SERVER_ERROR %s" % reason)


# ---------------------------------------------------------------------------
# Autotest helpers
# ---------------------------------------------------------------------------

func _check_autotest_message(msg: ChatMessage) -> void:
	if autotest_expect.is_empty():
		return
	if msg.text.contains(autotest_expect):
		autotest_matched = true


func _maybe_finish_autotest() -> void:
	if autotest_done:
		return
	var has_autotest := not autotest_send.is_empty() or not autotest_expect.is_empty()
	if not has_autotest:
		return
	var send_ok := autotest_send.is_empty() or autotest_sent
	var expect_ok := autotest_expect.is_empty() or autotest_matched
	if send_ok and expect_ok:
		autotest_done = true
		var summary := {
			"room": String(store.room_name.value),
			"name": String(store.username.value),
			"verified": saw_verified_badge,
			"history_on_join": saw_history_count,
			"total_messages": (store.messages.value as Array).size(),
			"members": (store.members.value as Array).size(),
		}
		print("CHAT_CLIENT_PASS %s" % JSON.stringify(summary))
		_disconnect_from_room()
		get_tree().quit(0)
