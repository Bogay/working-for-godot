class_name ReactiveVar
extends RefCounted

signal changed(new_value: Variant, old_value: Variant)

var _value: Variant = null
var _revision: int = 0

var value: Variant:
	get:
		return _value
	set(new_value):
		set_value(new_value)


func _init(initial_value: Variant = null) -> void:
	_value = initial_value


func get_value() -> Variant:
	return _value


func get_revision() -> int:
	return _revision


func set_value(new_value: Variant, force_notify: bool = false) -> void:
	if not force_notify and values_equal(_value, new_value):
		return
	var old_value: Variant = _value
	_value = new_value
	_revision += 1
	changed.emit(_value, old_value)


## Mutates or transforms the current value via updater(current) -> next_value.
func update(updater: Callable) -> void:
	set_value(updater.call(_value))


## Explicitly emits a change notification (useful after in-place Dictionary/Array mutation).
func notify() -> void:
	_revision += 1
	changed.emit(_value, _value)


static func values_equal(a: Variant, b: Variant) -> bool:
	if typeof(a) != typeof(b):
		return false
	var t := typeof(a)
	if t == TYPE_DICTIONARY or t == TYPE_ARRAY:
		return is_same(a, b)
	if a is DataClass and b is DataClass:
		return (a as DataClass).equals(b)
	return a == b


## Binds an effect callback to this ReactiveVar.
## Callback may accept either (new_value) or (new_value, old_value).
## If owner is provided, automatically disconnects on owner.tree_exiting (CONNECT_ONE_SHOT).
## Returns an unbind Callable for manual cleanup.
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
