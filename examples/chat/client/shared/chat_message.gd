class_name ChatMessage
extends "res://addons/ui_router/data/data_class.gd"

var id: int = 0
var sender: String = ""
var text: String = ""
var timestamp: int = 0
var kind: String = "chat" # "chat" | "system"
var verified: bool = false


static func make_chat(p_id: int, p_sender: String, p_text: String, p_timestamp: int, p_verified: bool = false):
	var msg = new()
	msg.id = p_id
	msg.sender = p_sender
	msg.text = p_text
	msg.timestamp = p_timestamp
	msg.kind = "chat"
	msg.verified = p_verified
	return msg


static func make_system(p_id: int, p_text: String, p_timestamp: int):
	var msg = new()
	msg.id = p_id
	msg.sender = "system"
	msg.text = p_text
	msg.timestamp = p_timestamp
	msg.kind = "system"
	msg.verified = false
	return msg
