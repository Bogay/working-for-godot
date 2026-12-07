class_name ValueRoute
extends UiRoute

## Emitted once when complete_with(value) is called, or with default_value if popped externally.
signal completed(value: Variant)

var default_value: Variant = null
var _resolved: bool = false


func _init(
	p_default_value: Variant = null,
	p_scene: PackedScene = null,
	p_builder: Callable = Callable(),
	p_transparent: bool = true,
	p_sync_url: bool = false
) -> void:
	super._init(p_scene, p_builder, p_transparent, false, p_sync_url)
	default_value = p_default_value


func is_resolved() -> bool:
	return _resolved


func complete_with(value: Variant) -> void:
	if _resolved:
		return
	_resolved = true
	# Pop BEFORE emitting completed so callers awaiting push_and_wait() see the updated stack.
	if router != null and is_instance_valid(router) and router.has_method("pop_route"):
		router.call("pop_route", self)
	completed.emit(value)


## Called by UiRouter when this route is popped, replaced, or cleared.
func resolve_default_if_needed() -> void:
	if _resolved:
		return
	_resolved = true
	completed.emit(default_value)
