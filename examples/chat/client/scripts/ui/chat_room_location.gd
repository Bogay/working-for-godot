class_name ChatRoomLocation
extends RouteLocation

var id: String = "lobby"
var name: String = ""


static func pattern() -> String:
	return "/rooms/:id"


static func of(room_id: String, display_name: String = "") -> ChatRoomLocation:
	var loc := ChatRoomLocation.new()
	loc.id = room_id
	loc.name = display_name
	return loc
