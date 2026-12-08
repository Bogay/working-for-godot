extends Node

const ChatMessageScript = preload("res://shared/chat_message.gd")
const ChatMemberScript = preload("res://shared/chat_member.gd")

const MAX_HISTORY := 100
const MAX_MESSAGE_LEN := 256
const MAX_NAME_LEN := 24

var room_name: String = "lobby"
var next_msg_id: int = 1
var roster_version: int = 0
var history: Array = []          # Array[ChatMessage]
var history_dirty: bool = false
var _sql_ready: bool = false

# peer_id -> ChatMember
var members: Dictionary = {}
# peer_id -> { "name": String, "verified": bool } (populated by edge auth before client_join)
var auth_identities: Dictionary = {}
# peer_id -> { "window_start_ms": int, "count": int }
var rate_limits: Dictionary = {}


func _ready() -> void:
	_init_sqlite()
	multiplayer.peer_connected.connect(_on_peer_connected)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)


func _init_sqlite() -> void:
	if _sql_ready:
		return
	_sql_ready = true
	CFStorage.sql("CREATE TABLE IF NOT EXISTS chat_history (id INTEGER PRIMARY KEY, payload TEXT NOT NULL)")
	var rows := CFStorage.sql("SELECT id, payload FROM chat_history ORDER BY id ASC")
	if rows.is_empty():
		return
	history.clear()
	var max_id := 0
	for row in rows:
		var parsed: Variant = JSON.parse_string(String(row.get("payload", "")))
		if parsed is Dictionary:
			var msg = ChatMessageScript.new(parsed as Dictionary)
			history.append(msg)
			if msg.id > max_id:
				max_id = msg.id
	while history.size() > MAX_HISTORY:
		history.pop_front()
	next_msg_id = maxi(next_msg_id, max_id + 1)
	history_dirty = false


func on_http_fetch(_req_json: String) -> String:
	return JSON.stringify({
		"status": 200,
		"body": {
			"room": room_name,
			"peers": members.size(),
			"state": JSON.parse_string(get_state_json()),
		},
	})


func set_room_name(name_str: String) -> String:
	var clean := name_str.strip_edges()
	if not clean.is_empty():
		room_name = clean
	return room_name


func on_peer_authenticated(arg_json: String) -> String:
	var parsed: Variant = JSON.parse_string(arg_json)
	if not (parsed is Dictionary):
		return "{\"ok\":false}"
	var data := parsed as Dictionary
	var peer_id := int(data.get("peer_id", 0))
	var identity: Variant = data.get("identity", null)
	if peer_id > 0 and identity is Dictionary:
		var id_dict := identity as Dictionary
		var sub := _sanitize_name(String(id_dict.get("sub", "")))
		auth_identities[peer_id] = {
			"name": sub,
			"verified": true,
		}
		return "{\"ok\":true}"
	return "{\"ok\":false}"


func load_history_json(json_str: String) -> String:
	var parsed: Variant = JSON.parse_string(json_str)
	if not (parsed is Array):
		return "{\"loaded\":0}"
	history.clear()
	var max_id := 0
	for item in (parsed as Array):
		if item is Dictionary:
			var msg = ChatMessageScript.new(item as Dictionary)
			history.append(msg)
			if msg.id > max_id:
				max_id = msg.id
	while history.size() > MAX_HISTORY:
		history.pop_front()
	next_msg_id = maxi(next_msg_id, max_id + 1)
	history_dirty = false
	return JSON.stringify({"loaded": history.size()})


func take_dirty_history_json(_unused: String = "") -> String:
	if not history_dirty:
		return ""
	history_dirty = false
	var out: Array = []
	for msg in history:
		out.append(msg.to_dict())
	return JSON.stringify(out)


func get_state_json(_unused: String = "") -> String:
	var member_list: Array = []
	for m in _sorted_members():
		member_list.append(m.to_dict())
	var msg_list: Array = []
	for msg in history:
		msg_list.append(msg.to_dict())
	return JSON.stringify({
		"room": room_name,
		"member_count": members.size(),
		"members": member_list,
		"message_count": history.size(),
		"messages": msg_list,
		"roster_version": roster_version,
	})


func _on_peer_connected(_peer_id: int) -> void:
	pass


func _on_peer_disconnected(peer_id: int) -> void:
	auth_identities.erase(peer_id)
	rate_limits.erase(peer_id)
	if not members.has(peer_id):
		return
	var departed = members[peer_id]
	members.erase(peer_id)
	roster_version += 1
	var sys_msg = _append_system_message("%s left #%s" % [departed.name, room_name])
	_broadcast_message(sys_msg)
	_broadcast_roster()


# ---------------------------------------------------------------------------
# @rpc contract (must match client/scripts/chat_main.gd in exact order)
# ---------------------------------------------------------------------------

@rpc("any_peer", "reliable")
func client_join(requested_name: String) -> void:
	var peer_id := multiplayer.get_remote_sender_id()
	if peer_id <= 0:
		return

	var verified := false
	var final_name := _sanitize_name(requested_name)
	if auth_identities.has(peer_id):
		var ident: Dictionary = auth_identities[peer_id]
		verified = bool(ident.get("verified", false))
		var auth_name := String(ident.get("name", ""))
		if not auth_name.is_empty():
			final_name = auth_name

	if final_name.is_empty():
		final_name = "Guest-%d" % peer_id

	var already_joined := members.has(peer_id)
	var old_name := ""
	if already_joined:
		old_name = String(members[peer_id].name)
		members[peer_id].name = final_name
		members[peer_id].verified = verified
	else:
		var member = ChatMemberScript.make(peer_id, final_name, verified, false)
		members[peer_id] = member

	roster_version += 1

	var history_dicts: Array = []
	for msg in history:
		history_dicts.append(msg.to_dict())
	var member_dicts := _serialize_members()

	rpc_id(peer_id, "server_welcome", peer_id, room_name, final_name, verified, history_dicts, member_dicts)

	if not already_joined:
		var badge := " (verified)" if verified else ""
		var sys_msg = _append_system_message("%s%s joined #%s" % [final_name, badge, room_name])
		_broadcast_message(sys_msg)
	elif old_name != final_name:
		var sys_msg = _append_system_message("%s is now known as %s" % [old_name, final_name])
		_broadcast_message(sys_msg)

	_broadcast_roster()


@rpc("any_peer", "reliable")
func client_send_message(text: String) -> void:
	var peer_id := multiplayer.get_remote_sender_id()
	if peer_id <= 0 or not members.has(peer_id):
		if peer_id > 0:
			rpc_id(peer_id, "server_error", "Join the room before sending messages.")
		return

	var clean := text.strip_edges()
	if clean.is_empty():
		return
	if clean.length() > MAX_MESSAGE_LEN:
		clean = clean.substr(0, MAX_MESSAGE_LEN)

	if not _check_rate_limit(peer_id):
		rpc_id(peer_id, "server_error", "Slow down! Rate limit exceeded.")
		return

	var member = members[peer_id]
	if member.typing:
		member.typing = false
		roster_version += 1
		_broadcast_roster()

	var msg = ChatMessageScript.make_chat(
		next_msg_id,
		member.name,
		clean,
		int(Time.get_unix_time_from_system()),
		member.verified
	)
	next_msg_id += 1
	_push_history(msg)
	_broadcast_message(msg)


@rpc("any_peer", "reliable")
func client_set_typing(is_typing: bool) -> void:
	var peer_id := multiplayer.get_remote_sender_id()
	if peer_id <= 0 or not members.has(peer_id):
		return
	var member = members[peer_id]
	if member.typing == is_typing:
		return
	member.typing = is_typing
	roster_version += 1
	_broadcast_roster()


@rpc("authority", "reliable")
func server_welcome(_peer_id: int, _room_name: String, _assigned_name: String, _verified: bool, _history_dicts: Array, _member_dicts: Array) -> void:
	pass


@rpc("authority", "reliable")
func server_message(_msg_dict: Dictionary) -> void:
	pass


@rpc("authority", "reliable")
func server_roster(_member_dicts: Array, _version: int) -> void:
	pass


@rpc("authority", "reliable")
func server_error(_reason: String) -> void:
	pass


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

func _append_system_message(text: String):
	var msg = ChatMessageScript.make_system(
		next_msg_id,
		text,
		int(Time.get_unix_time_from_system())
	)
	next_msg_id += 1
	_push_history(msg)
	return msg


func _push_history(msg) -> void:
	history.append(msg)
	while history.size() > MAX_HISTORY:
		history.pop_front()
	history_dirty = true
	CFStorage.sql(
		"INSERT OR REPLACE INTO chat_history (id, payload) VALUES (?, ?)",
		[int(msg.id), JSON.stringify(msg.to_dict())]
	)
	if history.size() >= MAX_HISTORY:
		var min_id := int(history[0].id)
		CFStorage.sql("DELETE FROM chat_history WHERE id < ?", [min_id])


func _broadcast_message(msg) -> void:
	var payload: Dictionary = msg.to_dict()
	for pid in members.keys():
		rpc_id(int(pid), "server_message", payload)


func _broadcast_roster() -> void:
	var member_dicts := _serialize_members()
	for pid in members.keys():
		rpc_id(int(pid), "server_roster", member_dicts, roster_version)


func _sorted_members() -> Array:
	var list: Array = members.values()
	list.sort_custom(func(a, b) -> bool:
		if a.name.to_lower() == b.name.to_lower():
			return a.peer_id < b.peer_id
		return a.name.to_lower() < b.name.to_lower()
	)
	return list


func _serialize_members() -> Array:
	var out: Array = []
	for m in _sorted_members():
		out.append(m.to_dict())
	return out


func _sanitize_name(raw: String) -> String:
	var trimmed := raw.strip_edges()
	var out := ""
	for i in range(trimmed.length()):
		var ch := trimmed.unicode_at(i)
		var ok := (ch >= 48 and ch <= 57) or (ch >= 65 and ch <= 90) or (ch >= 97 and ch <= 122) or ch == 32 or ch == 45 or ch == 95
		if ok:
			out += trimmed.substr(i, 1)
		if out.length() >= MAX_NAME_LEN:
			break
	return out.strip_edges()


func _check_rate_limit(peer_id: int) -> bool:
	var now_ms := Time.get_ticks_msec()
	var bucket: Dictionary = rate_limits.get(peer_id, { "window_start_ms": now_ms, "count": 0 })
	if now_ms - int(bucket["window_start_ms"]) > 5000:
		bucket = { "window_start_ms": now_ms, "count": 0 }
	bucket["count"] = int(bucket["count"]) + 1
	rate_limits[peer_id] = bucket
	return int(bucket["count"]) <= 12
