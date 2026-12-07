class_name RouteLocation
extends DataClass


## Override in subclasses to declare the route pattern (e.g. "/room/:id").
func get_pattern() -> String:
	return "/"


## Formats this typed location into a normalized URL string.
## Fields matching :param or *wildcard go into the path; other fields become query params.
## When omit_defaults is true, query fields equal to their default value are omitted.
func to_url(omit_defaults: bool = true) -> String:
	var defaults: Dictionary = {}
	if omit_defaults:
		var script: Script = get_script()
		if script != null:
			var blank: Variant = script.new()
			if blank is DataClass:
				defaults = (blank as DataClass).to_dict()
	return RouteMatch.format_pattern(get_pattern(), to_dict(), defaults)


## Parses a RouteMatch (path params + query params) into a typed RouteLocation instance.
## Path params take precedence over query params if names collide.
static func from_match(script_cls: Script, route_match: RouteMatch) -> RouteLocation:
	if script_cls == null or route_match == null:
		return null
	var merged: Dictionary = route_match.query.duplicate(true)
	for k in route_match.params:
		merged[k] = route_match.params[k]
	var inst := DataClass.create(script_cls, merged)
	return inst as RouteLocation if inst is RouteLocation else null
