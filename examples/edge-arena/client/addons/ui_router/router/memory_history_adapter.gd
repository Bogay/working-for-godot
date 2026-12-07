class_name MemoryHistoryAdapter
extends HistoryAdapter

var _entries: Array[String] = []
var _index: int = -1


func _init(initial_url: String = "") -> void:
	if not initial_url.is_empty():
		_entries.append(initial_url)
		_index = 0


func get_current_url() -> String:
	if _index >= 0 and _index < _entries.size():
		return _entries[_index]
	return ""


func get_entries() -> Array[String]:
	return _entries.duplicate()


func get_index() -> int:
	return _index


func push_url(url: String) -> void:
	if _index >= 0 and _index < _entries.size() - 1:
		_entries.resize(_index + 1)
	_entries.append(url)
	_index = _entries.size() - 1


func replace_url(url: String) -> void:
	if _entries.is_empty():
		_entries.append(url)
		_index = 0
	else:
		_entries[_index] = url


func go_back() -> void:
	if _index > 0:
		_index -= 1
		location_changed.emit(_entries[_index])


func simulate_back() -> bool:
	if _index <= 0:
		return false
	_index -= 1
	location_changed.emit(_entries[_index])
	return true


func simulate_forward() -> bool:
	if _index < 0 or _index >= _entries.size() - 1:
		return false
	_index += 1
	location_changed.emit(_entries[_index])
	return true
