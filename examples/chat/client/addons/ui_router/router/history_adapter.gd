class_name HistoryAdapter
extends RefCounted

## Emitted when external navigation occurs (e.g. browser Back/Forward).
signal location_changed(url: String)


func get_current_url() -> String:
	return "/"


func push_url(_url: String) -> void:
	pass


func replace_url(_url: String) -> void:
	pass


func go_back() -> void:
	pass


func dispose() -> void:
	pass
