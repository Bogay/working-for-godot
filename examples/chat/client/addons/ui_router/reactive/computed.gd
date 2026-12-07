class_name Computed
extends RefCounted

signal changed(new_value: Variant, old_value: Variant)

var _deps: Array = []
var _compute_fn: Callable = Callable()
var _value: Variant = null
var _revision: int = 0
var _disposed: bool = false
var _dep_handler: Callable = Callable()

var value: Variant:
	get:
		return _value


func _init(deps: Array, compute_fn: Callable) -> void:
	_deps = deps.duplicate()
	_compute_fn = compute_fn
	_dep_handler = _on_dependency_changed
	_value = _compute_fn.call()
	for dep in _deps:
		if dep != null and dep.has_signal("changed"):
			dep.connect("changed", _dep_handler)


func get_value() -> Variant:
	return _value


func get_revision() -> int:
	return _revision


func recompute(force_notify: bool = false) -> void:
	if _disposed or not _compute_fn.is_valid():
		return
	var next_value: Variant = _compute_fn.call()
	if not force_notify and ReactiveVar.values_equal(_value, next_value):
		return
	var old_value: Variant = _value
	_value = next_value
	_revision += 1
	changed.emit(_value, old_value)


func _on_dependency_changed(_new_val: Variant, _old_val: Variant) -> void:
	recompute()


func bind_effect(callback: Callable, owner: Node = null, immediate: bool = true) -> Callable:
	var state := {"active": true}
	var arg_count := callback.get_argument_count()

	var invoke := func(new_val: Variant, old_val: Variant) -> void:
		if not state["active"]:
			return
		if owner != null and not is_instance_valid(owner):
			state["active"] = false
			return
		if arg_count == 1:
			callback.call(new_val)
		else:
			callback.call(new_val, old_val)

	var on_changed := func(new_val: Variant, old_val: Variant) -> void:
		invoke.call(new_val, old_val)

	var unbind_ref: Array[Callable] = []
	var on_owner_exiting := func() -> void:
		if not unbind_ref.is_empty():
			unbind_ref[0].call()

	var unbind := func() -> void:
		if not state["active"]:
			return
		state["active"] = false
		if changed.is_connected(on_changed):
			changed.disconnect(on_changed)
		if owner != null and is_instance_valid(owner) and owner.tree_exiting.is_connected(on_owner_exiting):
			owner.tree_exiting.disconnect(on_owner_exiting)
		unbind_ref.clear()

	unbind_ref.append(unbind)
	changed.connect(on_changed)

	if owner != null:
		owner.tree_exiting.connect(on_owner_exiting, CONNECT_ONE_SHOT)

	if immediate:
		invoke.call(_value, _value)

	return unbind


func dispose() -> void:
	if _disposed:
		return
	_disposed = true
	for dep in _deps:
		if dep != null and is_instance_valid(dep) and dep.has_signal("changed"):
			if dep.is_connected("changed", _dep_handler):
				dep.disconnect("changed", _dep_handler)
	_deps.clear()
	_compute_fn = Callable()
	_dep_handler = Callable()
