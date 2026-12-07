class_name ChatStore
extends UiStore

var server_url := ReactiveVar.new("ws://127.0.0.1:8787")
var room_name := ReactiveVar.new("lobby")
var username := ReactiveVar.new("")
var my_peer_id := ReactiveVar.new(0)
var verified := ReactiveVar.new(false)
var auth_token := ReactiveVar.new("")
var status := ReactiveVar.new("Disconnected")
var connected := ReactiveVar.new(false)
var error_banner := ReactiveVar.new("")
var messages := ReactiveVar.new([])
var members := ReactiveVar.new([])
var roster_version := ReactiveVar.new(0)

var message_count: Computed
var member_count: Computed
var typing_summary: Computed


func _init() -> void:
	message_count = Computed.new([messages], func() -> int:
		return (messages.value as Array).size()
	)
	member_count = Computed.new([members], func() -> int:
		return (members.value as Array).size()
	)
	typing_summary = Computed.new([members, my_peer_id], func() -> String:
		var self_id := int(my_peer_id.value)
		var typers: Array[String] = []
		for item in (members.value as Array):
			if item is ChatMember:
				var m := item as ChatMember
				if m.typing and m.peer_id != self_id:
					typers.append(m.name)
		if typers.is_empty():
			return ""
		if typers.size() == 1:
			return "%s is typing..." % typers[0]
		if typers.size() == 2:
			return "%s and %s are typing..." % [typers[0], typers[1]]
		return "%d people are typing..." % typers.size()
	)


func set_welcome(p_peer_id: int, p_room: String, p_name: String, p_verified: bool, history_dicts: Array, member_dicts: Array) -> void:
	my_peer_id.value = p_peer_id
	room_name.value = p_room
	username.value = p_name
	verified.value = p_verified
	connected.value = true
	status.value = "Connected (#%s)" % p_room
	error_banner.value = ""

	var parsed_msgs: Array = []
	for d in history_dicts:
		if d is Dictionary:
			parsed_msgs.append(ChatMessage.new(d as Dictionary))
	messages.value = parsed_msgs

	apply_roster(member_dicts, int(roster_version.value) + 1)


func append_message_dict(msg_dict: Dictionary) -> ChatMessage:
	var msg := ChatMessage.new(msg_dict)
	var next: Array = (messages.value as Array).duplicate()
	next.append(msg)
	while next.size() > 120:
		next.pop_front()
	messages.value = next
	return msg


func apply_roster(member_dicts: Array, version: int) -> void:
	var parsed: Array = []
	for d in member_dicts:
		if d is Dictionary:
			parsed.append(ChatMember.new(d as Dictionary))
	members.value = parsed
	roster_version.value = version


func reset_connection(reason: String = "Disconnected") -> void:
	connected.value = false
	my_peer_id.value = 0
	verified.value = false
	status.value = reason
	members.value = []


func dispose() -> void:
	message_count.dispose()
	member_count.dispose()
	typing_summary.dispose()
	super.dispose()
