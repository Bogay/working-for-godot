class_name ArenaRoomLocation
extends RouteLocation

var id: String = "arena-1"
var name: String = "Player"


func get_pattern() -> String:
	return "/room/:id"


static func of(p_id: String, p_name: String = "Player") -> ArenaRoomLocation:
	var loc := ArenaRoomLocation.new()
	loc.id = p_id.strip_edges() if not p_id.strip_edges().is_empty() else "arena-1"
	loc.name = p_name.strip_edges() if not p_name.strip_edges().is_empty() else "Player"
	return loc
