class_name UiStore
extends RefCounted

var _disposed: bool = false


## Override in subclasses to reset reactive state back to initial defaults.
func reset() -> void:
	pass


## Override in subclasses for custom teardown logic.
func _on_dispose() -> void:
	pass


## Disposes all Computed properties declared on this store and invokes _on_dispose().
func dispose() -> void:
	if _disposed:
		return
	_disposed = true
	for prop in get_property_list():
		var usage: int = int(prop["usage"])
		if (usage & PROPERTY_USAGE_SCRIPT_VARIABLE) == 0:
			continue
		var val: Variant = get(String(prop["name"]))
		if val is Computed:
			(val as Computed).dispose()
	_on_dispose()
