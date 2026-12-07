class_name EdgeArenaStore
extends UiStore

var server_url := ReactiveVar.new("ws://127.0.0.1:8787")
var room_name := ReactiveVar.new("arena-1")
var player_name := ReactiveVar.new("Player")

var is_connected := ReactiveVar.new(false)
var is_connecting := ReactiveVar.new(false)
var my_peer_id := ReactiveVar.new(0)
var connection_status := ReactiveVar.new("Disconnected")

var server_tick := ReactiveVar.new(0)
var ping_ms := ReactiveVar.new(-1)
var leaderboard_text := ReactiveVar.new("(no players)")
var events_text := ReactiveVar.new("")

var stats_text: Computed
var connect_btn_text: Computed

var _event_lines: Array[String] = []


func _init() -> void:
	stats_text = Computed.new(
		[ping_ms, server_tick],
		func() -> String:
			var p := int(ping_ms.value)
			var ping_str := "%d ms" % p if p >= 0 else "-- ms"
			return "Ping: %s | Tick: %d" % [ping_str, int(server_tick.value)]
	)
	connect_btn_text = Computed.new(
		[is_connected, is_connecting],
		func() -> String:
			if bool(is_connected.value):
				return "Disconnect"
			if bool(is_connecting.value):
				return "Cancel"
			return "Connect"
	)


func push_event(msg: String) -> void:
	_event_lines.append(msg)
	while _event_lines.size() > 10:
		_event_lines.pop_front()
	var rev := _event_lines.duplicate()
	rev.reverse()
	events_text.value = "\n".join(rev)


func update_leaderboard(players: Dictionary, local_peer_id: int) -> void:
	if players.is_empty():
		leaderboard_text.value = "(no players)"
		return

	var arr := players.values()
	arr.sort_custom(func(a, b):
		if a["score"] != b["score"]:
			return a["score"] > b["score"]
		return a["id"] < b["id"]
	)
	var lines := PackedStringArray()
	for p in arr:
		var tag := "[BOT]" if p["is_bot"] else ("(you)" if p["id"] == local_peer_id else "")
		lines.append("%s %s : %d" % [p["name"], tag, p["score"]])
	# ReactiveVar suppresses duplicate strings automatically (zero redraws if unchanged).
	leaderboard_text.value = "\n".join(lines)


func reset_connection_state() -> void:
	is_connecting.value = false
	is_connected.value = false
	my_peer_id.value = 0
	connection_status.value = "Disconnected"
	leaderboard_text.value = "(no players)"
