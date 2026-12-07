class_name UiRoute
extends RefCounted

var route_name: String = ""
var path: String = "/"
var params: Dictionary = {}
var query: Dictionary = {}
## Strongly typed location parsed from URL (populated when registered or navigated with RouteLocation).
var location: RouteLocation = null
## Initial props/payload for this route (may be a Dictionary or a typed DataClass).
var props: Variant = {}

## If true, routes underneath in the stack stay visible.
var transparent: bool = false
## If true, the view node is detached rather than freed when popped (and freed when router exits).
var maintain_state: bool = false
## If true, pushing/popping this route synchronizes with the HistoryAdapter URL.
var sync_url: bool = true

var view: Node = null
var router: Node = null

var _scene: PackedScene = null
var _builder: Callable = Callable()


func _init(
	p_scene: PackedScene = null,
	p_builder: Callable = Callable(),
	p_transparent: bool = false,
	p_maintain_state: bool = false,
	p_sync_url: bool = true
) -> void:
	_scene = p_scene
	_builder = p_builder
	transparent = p_transparent
	maintain_state = p_maintain_state
	sync_url = p_sync_url


static func from_scene(
	scene: PackedScene,
	p_transparent: bool = false,
	p_maintain_state: bool = false,
	p_sync_url: bool = true
) -> UiRoute:
	return UiRoute.new(scene, Callable(), p_transparent, p_maintain_state, p_sync_url)


static func from_builder(
	builder: Callable,
	p_transparent: bool = false,
	p_maintain_state: bool = false,
	p_sync_url: bool = true
) -> UiRoute:
	return UiRoute.new(null, builder, p_transparent, p_maintain_state, p_sync_url)


func apply_match(route_match: RouteMatch, p_props: Variant = {}) -> void:
	route_name = route_match.pattern
	path = route_match.path
	params = route_match.params.duplicate(true)
	query = route_match.query.duplicate(true)
	if p_props is DataClass:
		props = (p_props as DataClass).clone()
	elif p_props is Dictionary:
		props = (p_props as Dictionary).duplicate(true)
	else:
		props = p_props


func get_url() -> String:
	return RouteMatch.build_url(path, query)


func build() -> Node:
	if _builder.is_valid():
		return _builder.call(self)
	if _scene != null:
		return _scene.instantiate()
	return null


func on_enter() -> void:
	if view == null or not is_instance_valid(view):
		return
	if view.has_method("hydrate"):
		if props is DataClass:
			view.call("hydrate", props)
		elif props is Dictionary:
			var initial_props := (props as Dictionary).duplicate(true)
			if not params.is_empty() and not initial_props.has("params"):
				initial_props["params"] = params.duplicate(true)
			if not query.is_empty() and not initial_props.has("query"):
				initial_props["query"] = query.duplicate(true)
			view.call("hydrate", initial_props)
		else:
			view.call("hydrate", props)
	if view.has_method("on_route_enter"):
		view.call("on_route_enter", self)


func on_exit() -> void:
	if view != null and is_instance_valid(view) and view.has_method("on_route_exit"):
		view.call("on_route_exit", self)


func on_focus() -> void:
	if view != null and is_instance_valid(view) and view.has_method("on_route_focus"):
		view.call("on_route_focus", self)


func on_blur() -> void:
	if view != null and is_instance_valid(view) and view.has_method("on_route_blur"):
		view.call("on_route_blur", self)
