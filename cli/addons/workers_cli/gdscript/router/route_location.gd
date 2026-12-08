class_name WfgRouteLocation
extends RefCounted

## Base class for typed route locations shared between client and server.
## Works standalone without requiring ui_router's DataClass, while keeping
## the same get_pattern() / to_url() / from_match() contract.

const RouteMatch = preload("route_match.gd")


## Override in subclasses to declare the route pattern (e.g. "/actor/:id").
func get_pattern() -> String:
	return "/"


func to_dict() -> Dictionary:
	var out: Dictionary = {}
	for prop in get_property_list():
		var usage: int = int(prop.get("usage", 0))
		if (usage & PROPERTY_USAGE_SCRIPT_VARIABLE) == 0:
			continue
		var prop_name := String(prop.get("name", ""))
		if prop_name.is_empty() or prop_name.begins_with("_"):
			continue
		out[prop_name] = get(prop_name)
	return out


func to_url(omit_defaults: bool = true) -> String:
	var defaults: Dictionary = {}
	if omit_defaults:
		var script: Script = get_script()
		if script != null:
			var blank: Variant = script.new()
			if blank != null and blank.has_method("to_dict"):
				defaults = blank.to_dict()
	return RouteMatch.format_pattern(get_pattern(), to_dict(), defaults)


static func from_match(script_cls: Script, route_match: Variant) -> Variant:
	if script_cls == null or route_match == null:
		return null
	var merged: Dictionary = route_match.query.duplicate(true)
	for k in route_match.params:
		merged[k] = route_match.params[k]
	var inst: Variant = script_cls.new()
	if inst == null:
		return null
	for prop in inst.get_property_list():
		var usage: int = int(prop.get("usage", 0))
		if (usage & PROPERTY_USAGE_SCRIPT_VARIABLE) == 0:
			continue
		var prop_name := String(prop.get("name", ""))
		if not merged.has(prop_name):
			continue
		var raw_val: Variant = merged[prop_name]
		var target_type: int = int(prop.get("type", TYPE_NIL))
		inst.set(prop_name, _coerce_value(raw_val, target_type))
	return inst


static func _coerce_value(val: Variant, target_type: int) -> Variant:
	if target_type == TYPE_NIL or typeof(val) == target_type:
		return val
	match target_type:
		TYPE_STRING:
			return str(val)
		TYPE_INT:
			return int(str(val))
		TYPE_FLOAT:
			return float(str(val))
		TYPE_BOOL:
			if typeof(val) == TYPE_STRING:
				var lower := String(val).to_lower()
				return lower == "true" or lower == "1" or lower == "yes"
			return bool(val)
		_:
			return val
