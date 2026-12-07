class_name ChatMember
extends "res://addons/ui_router/data/data_class.gd"

var peer_id: int = 0
var name: String = ""
var verified: bool = false
var typing: bool = false


static func make(p_peer_id: int, p_name: String, p_verified: bool = false, p_typing: bool = false):
	var member = new()
	member.peer_id = p_peer_id
	member.name = p_name
	member.verified = p_verified
	member.typing = p_typing
	return member
