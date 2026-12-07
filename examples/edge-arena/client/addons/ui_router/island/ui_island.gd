class_name UiIsland
extends Control

## Generic outbound intent signal for reporting authoritative actions to parent/transport layers.
## Payload may be a typed DataClass or a Dictionary.
signal intent_emitted(action: StringName, payload: Variant)

var is_hydrated: bool = false
var remote_version: int = -1
var _local_signals_bound: bool = false
var _rendered: bool = false


func _ready() -> void:
	_mount_render_if_needed()


func _mount_render_if_needed() -> void:
	if _rendered:
		return
	_rendered = true
	var rendered: Variant = render()
	if rendered is UiEl:
		(rendered as UiEl).mount_into(self)
	elif rendered is Node:
		add_child(rendered as Node)


## Optional single-file component render hook (code SFC style).
## Return a UiEl or Node to mount inside this island; return null for .tscn-backed islands.
func render() -> Variant:
	return null


static func _extract_version(payload: Variant) -> int:
	if payload is Dictionary:
		var d := payload as Dictionary
		return int(d["version"]) if d.has("version") else -1
	if payload is Object and "version" in payload:
		return int(payload.get("version"))
	return -1


## Idempotent initial hydration entry point (accepts Dictionary or typed DataClass).
## Guarantees _bind_local_signals() runs at most once even if hydrate() is called repeatedly.
func hydrate(initial_props: Variant = {}) -> void:
	_mount_render_if_needed()

	if not _local_signals_bound:
		_local_signals_bound = true
		_bind_local_signals()

	var incoming_version := _extract_version(initial_props)
	if incoming_version >= 0:
		remote_version = incoming_version
	elif remote_version < 0:
		remote_version = 0

	is_hydrated = true
	_on_hydrate(initial_props)


## Applies an external/server snapshot (Dictionary or typed DataClass) if its version is newer.
## Returns true if applied, false if ignored as stale.
func sync_remote(snapshot: Variant) -> bool:
	var incoming_version := _extract_version(snapshot)
	if incoming_version >= 0:
		if incoming_version <= remote_version:
			return false
		remote_version = incoming_version

	_on_sync_remote(snapshot)
	return true


func emit_intent(action: StringName, payload: Variant = {}) -> void:
	intent_emitted.emit(action, payload)


## Override in subclasses to wire internal Control signals once.
func _bind_local_signals() -> void:
	pass


## Override in subclasses to populate initial UI from props without clobbering local state.
func _on_hydrate(_initial_props: Variant) -> void:
	pass


## Override in subclasses to reconcile authoritative remote updates while preserving local transient state.
func _on_sync_remote(_snapshot: Variant) -> void:
	pass
