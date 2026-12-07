class_name UiRouter
extends Control

signal route_changed(current: UiRoute, previous: UiRoute)
signal stack_changed(depth: int)

@export var outlet_path: NodePath
@export var pop_modal_on_cancel: bool = true

var history: HistoryAdapter = null

var _routes: Array[Dictionary] = []
var _stack: Array[UiRoute] = []
var _cached_views: Dictionary = {} # pattern -> Node (for maintain_state)
var _stores: Dictionary = {} # Script -> UiStore (Pinia-style scoped stores)
var _syncing_from_history: bool = false


func _init() -> void:
	set_history_adapter(MemoryHistoryAdapter.new())


func _unhandled_input(event: InputEvent) -> void:
	if not pop_modal_on_cancel or _stack.size() <= 1:
		return
	if event.is_action_pressed(&"ui_cancel"):
		var top: UiRoute = _stack.back()
		if top is ValueRoute or (top.transparent and not top.sync_url):
			pop()
			if get_viewport() != null:
				get_viewport().set_input_as_handled()


func _exit_tree() -> void:
	clear()
	for pattern in _cached_views:
		var cached_node: Node = _cached_views[pattern]
		if is_instance_valid(cached_node):
			cached_node.queue_free()
	_cached_views.clear()
	for store_cls in _stores:
		var store: UiStore = _stores[store_cls]
		if store != null:
			store.dispose()
	_stores.clear()
	if history != null:
		if history.location_changed.is_connected(_on_history_location_changed):
			history.location_changed.disconnect(_on_history_location_changed)
		history.dispose()


## Returns the scoped UiStore instance for store_cls, lazily creating it if needed.
func use_store(store_cls: Script) -> UiStore:
	if store_cls == null:
		return null
	if _stores.has(store_cls):
		return _stores[store_cls] as UiStore
	var inst: Variant = store_cls.new()
	if not (inst is UiStore):
		push_error("[UiRouter] Store script does not extend UiStore: %s" % store_cls.resource_path)
		return null
	var store := inst as UiStore
	_stores[store_cls] = store
	return store


## Registers a pre-built or mock UiStore instance for this router scope.
func provide_store(store: UiStore) -> void:
	if store == null:
		return
	var store_cls: Script = store.get_script()
	if store_cls == null:
		return
	if _stores.has(store_cls) and _stores[store_cls] != store:
		(_stores[store_cls] as UiStore).dispose()
	_stores[store_cls] = store


func has_store(store_cls: Script) -> bool:
	return _stores.has(store_cls)


func reset_stores() -> void:
	for store_cls in _stores:
		var store: UiStore = _stores[store_cls]
		if store != null:
			store.reset()


func get_outlet() -> Node:
	if not outlet_path.is_empty():
		var target := get_node_or_null(outlet_path)
		if target != null:
			return target
	return self


func set_history_adapter(adapter: HistoryAdapter) -> void:
	if history != null:
		if history.location_changed.is_connected(_on_history_location_changed):
			history.location_changed.disconnect(_on_history_location_changed)
		history.dispose()
	history = adapter
	if history != null:
		history.location_changed.connect(_on_history_location_changed)


func use_web_history(mode: WebHistoryAdapter.Mode = WebHistoryAdapter.Mode.HASH, base_path: String = "") -> void:
	if OS.has_feature("web"):
		set_history_adapter(WebHistoryAdapter.new(mode, base_path))
	else:
		set_history_adapter(MemoryHistoryAdapter.new())


func _resolve_registration_target(target: Variant) -> Dictionary:
	if target is String:
		return {
			"pattern": RouteMatch.normalize_path(target as String),
			"location_class": null,
		}
	if target is Script:
		var probe: Variant = (target as Script).new()
		if probe is RouteLocation:
			return {
				"pattern": RouteMatch.normalize_path((probe as RouteLocation).get_pattern()),
				"location_class": target as Script,
			}
	push_error("[UiRouter] Invalid route registration target (expected String pattern or RouteLocation Script): %s" % str(target))
	return {}


func _resolve_url_string(target: Variant) -> String:
	if target is String:
		return target as String
	if target is RouteLocation:
		return (target as RouteLocation).to_url()
	return ""


func register_scene(target: Variant, scene: PackedScene, options: Dictionary = {}) -> void:
	var info := _resolve_registration_target(target)
	if info.is_empty():
		return
	_routes.append({
		"pattern": info["pattern"],
		"location_class": info["location_class"],
		"kind": "scene",
		"scene": scene,
		"options": options.duplicate(true),
	})


func register_builder(target: Variant, builder: Callable, options: Dictionary = {}) -> void:
	var info := _resolve_registration_target(target)
	if info.is_empty():
		return
	_routes.append({
		"pattern": info["pattern"],
		"location_class": info["location_class"],
		"kind": "builder",
		"builder": builder,
		"options": options.duplicate(true),
	})


func register_route(target: Variant, route_factory: Callable) -> void:
	var info := _resolve_registration_target(target)
	if info.is_empty():
		return
	_routes.append({
		"pattern": info["pattern"],
		"location_class": info["location_class"],
		"kind": "route_factory",
		"factory": route_factory,
	})


func match_url(target: Variant) -> Dictionary:
	var raw_url := _resolve_url_string(target)
	if raw_url.is_empty():
		return {}
	for entry in _routes:
		var m := RouteMatch.match_pattern(entry["pattern"], raw_url)
		if m != null:
			return {"entry": entry, "match": m}
	return {}


func _instantiate_route_from_target(target: Variant, props: Variant = {}) -> UiRoute:
	var raw_url := _resolve_url_string(target)
	var found := match_url(raw_url)
	if found.is_empty():
		push_warning("[UiRouter] No route matched URL: %s" % raw_url)
		return null

	var entry: Dictionary = found["entry"]
	var m: RouteMatch = found["match"]
	var route: UiRoute = null

	match entry["kind"]:
		"scene":
			var opts: Dictionary = entry["options"]
			route = UiRoute.from_scene(
				entry["scene"],
				bool(opts.get("transparent", false)),
				bool(opts.get("maintain_state", false)),
				bool(opts.get("sync_url", true))
			)
		"builder":
			var opts: Dictionary = entry["options"]
			route = UiRoute.from_builder(
				entry["builder"],
				bool(opts.get("transparent", false)),
				bool(opts.get("maintain_state", false)),
				bool(opts.get("sync_url", true))
			)
		"route_factory":
			var factory: Callable = entry["factory"]
			route = factory.call(m, props)

	if route != null:
		route.apply_match(m, props)
		if target is RouteLocation:
			route.location = (target as RouteLocation).clone() as RouteLocation
		elif entry.get("location_class") != null:
			route.location = RouteLocation.from_match(entry["location_class"] as Script, m)
	return route


func get_current_route() -> UiRoute:
	if _stack.is_empty():
		return null
	return _stack[_stack.size() - 1]


func get_stack_depth() -> int:
	return _stack.size()


func get_stack() -> Array[UiRoute]:
	return _stack.duplicate()


## Starts the router using a String URL or RouteLocation (honoring existing deep-link URL if matched).
func start(initial_target: Variant = "/", props: Variant = {}) -> UiRoute:
	var target: Variant = initial_target
	if history != null:
		var existing := history.get_current_url()
		if not existing.is_empty() and not match_url(existing).is_empty():
			target = existing
	return replace(target, props)


func push_path(target: Variant, props: Variant = {}) -> UiRoute:
	return push(target, props)


## Pushes a UiRoute, RouteLocation, or String URL onto the stack.
func push(target: Variant, props: Variant = {}) -> UiRoute:
	var route: UiRoute = null
	if target is UiRoute:
		route = target as UiRoute
	else:
		route = _instantiate_route_from_target(target, props)
	if route == null:
		return null

	var previous := get_current_route()
	if previous != null:
		previous.on_blur()

	_mount_route(route)
	_stack.append(route)
	_update_visibility()

	route.on_enter()
	route.on_focus()

	if route.sync_url and history != null and not _syncing_from_history:
		if _stack.size() == 1 and history.get_current_url().is_empty():
			history.replace_url(route.get_url())
		else:
			history.push_url(route.get_url())

	stack_changed.emit(_stack.size())
	route_changed.emit(route, previous)
	return route


func push_and_wait(route: ValueRoute) -> Variant:
	if route == null:
		return null
	push(route)
	return await route.completed


func replace_path(target: Variant, props: Variant = {}) -> UiRoute:
	return replace(target, props)


## Replaces the top route with a UiRoute, RouteLocation, or String URL.
func replace(target: Variant, props: Variant = {}) -> UiRoute:
	var route: UiRoute = null
	if target is UiRoute:
		route = target as UiRoute
	else:
		route = _instantiate_route_from_target(target, props)
	if route == null:
		return null

	var previous := get_current_route()
	if previous != null:
		previous.on_blur()
		previous.on_exit()
		_stack.pop_back()
		_unmount_route(previous)
		if previous is ValueRoute:
			(previous as ValueRoute).resolve_default_if_needed()

	_mount_route(route)
	_stack.append(route)
	_update_visibility()

	route.on_enter()
	route.on_focus()

	if route.sync_url and history != null and not _syncing_from_history:
		history.replace_url(route.get_url())

	stack_changed.emit(_stack.size())
	route_changed.emit(route, previous)
	return route


func pop(allow_empty: bool = false) -> bool:
	if _stack.is_empty():
		return false
	if not allow_empty and _stack.size() <= 1:
		return false

	var popped: UiRoute = _stack.pop_back()
	popped.on_blur()
	popped.on_exit()
	_unmount_route(popped)
	if popped is ValueRoute:
		(popped as ValueRoute).resolve_default_if_needed()

	var current := get_current_route()
	_update_visibility()
	if current != null:
		current.on_focus()

	if popped.sync_url and history != null and not _syncing_from_history:
		var next_url := _find_top_synced_url()
		if not next_url.is_empty():
			history.replace_url(next_url)

	stack_changed.emit(_stack.size())
	route_changed.emit(current, popped)
	return true


func pop_route(target: UiRoute) -> bool:
	var idx := _stack.find(target)
	if idx == -1:
		return false

	var was_top := idx == _stack.size() - 1
	var previous_top := get_current_route()

	if was_top:
		target.on_blur()
	target.on_exit()
	_stack.remove_at(idx)
	_unmount_route(target)
	if target is ValueRoute:
		(target as ValueRoute).resolve_default_if_needed()

	var current := get_current_route()
	_update_visibility()
	if was_top and current != null:
		current.on_focus()

	if was_top and target.sync_url and history != null and not _syncing_from_history:
		var next_url := _find_top_synced_url()
		if not next_url.is_empty():
			history.replace_url(next_url)

	stack_changed.emit(_stack.size())
	if was_top:
		route_changed.emit(current, previous_top)
	return true


func pop_until(predicate: Callable) -> int:
	var count := 0
	while _stack.size() > 1:
		var top := get_current_route()
		if predicate.call(top):
			break
		if not pop(false):
			break
		count += 1
	return count


func clear() -> void:
	while not _stack.is_empty():
		pop(true)


func _mount_route(route: UiRoute) -> void:
	route.router = self
	var view: Node = null

	if route.maintain_state and not route.route_name.is_empty() and _cached_views.has(route.route_name):
		var cached: Node = _cached_views[route.route_name]
		if is_instance_valid(cached):
			view = cached
			_cached_views.erase(route.route_name)

	if view == null:
		view = route.build()

	route.view = view
	if view != null:
		if view is Control:
			var ctrl := view as Control
			ctrl.set_anchors_preset(Control.PRESET_FULL_RECT)
		var outlet := get_outlet()
		if view.get_parent() != outlet:
			outlet.add_child(view)
		else:
			outlet.move_child(view, outlet.get_child_count() - 1)


func _unmount_route(route: UiRoute) -> void:
	var view := route.view
	if view != null and is_instance_valid(view):
		var parent := view.get_parent()
		if route.maintain_state and not route.route_name.is_empty():
			if parent != null:
				parent.remove_child(view)
			_cached_views[route.route_name] = view
		else:
			if parent != null:
				parent.remove_child(view)
			view.queue_free()
	route.view = null
	route.router = null


func _update_visibility() -> void:
	var obscured := false
	for i in range(_stack.size() - 1, -1, -1):
		var r := _stack[i]
		if r.view != null and is_instance_valid(r.view) and r.view is CanvasItem:
			(r.view as CanvasItem).visible = not obscured
		if not r.transparent:
			obscured = true


func _find_top_synced_url() -> String:
	for i in range(_stack.size() - 1, -1, -1):
		if _stack[i].sync_url:
			return _stack[i].get_url()
	return ""


func _on_history_location_changed(url: String) -> void:
	_syncing_from_history = true
	var top := get_current_route()
	# If an ephemeral modal (sync_url == false) is open, Back closes it first.
	if top != null and not top.sync_url:
		pop(false)
		_syncing_from_history = false
		return

	# If the route directly underneath matches the target URL, pop to it.
	if _stack.size() >= 2 and _stack[_stack.size() - 2].get_url() == url:
		pop(false)
		_syncing_from_history = false
		return

	if not match_url(url).is_empty():
		replace_path(url)
	_syncing_from_history = false
