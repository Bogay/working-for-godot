class_name WebHistoryAdapter
extends HistoryAdapter

enum Mode {
	HASH,
	PATH,
}

var mode: Mode = Mode.HASH
var base_path: String = ""

var _is_web: bool = false
var _listener_cb: JavaScriptObject = null


func _init(p_mode: Mode = Mode.HASH, p_base_path: String = "") -> void:
	mode = p_mode
	base_path = _normalize_base_path(p_base_path)
	_is_web = OS.has_feature("web")
	if _is_web:
		_attach_listeners()


func _normalize_base_path(raw: String) -> String:
	var p := raw.strip_edges()
	if p.is_empty() or p == "/":
		return ""
	if not p.begins_with("/"):
		p = "/" + p
	while p.ends_with("/"):
		p = p.substr(0, p.length() - 1)
	return p


func _attach_listeners() -> void:
	var win := JavaScriptBridge.get_interface("window")
	if win == null:
		return
	_listener_cb = JavaScriptBridge.create_callback(_on_browser_navigation)
	win.addEventListener("popstate", _listener_cb)
	if mode == Mode.HASH:
		win.addEventListener("hashchange", _listener_cb)


func _on_browser_navigation(_args: Array) -> void:
	location_changed.emit(get_current_url())


func get_current_url() -> String:
	if not _is_web:
		return ""
	if mode == Mode.HASH:
		var raw_hash := String(JavaScriptBridge.eval("window.location.hash || ''"))
		if raw_hash.begins_with("#"):
			raw_hash = raw_hash.substr(1)
		if raw_hash.is_empty():
			return ""
		return raw_hash
	else:
		var pathname := String(JavaScriptBridge.eval("window.location.pathname || '/'"))
		var search := String(JavaScriptBridge.eval("window.location.search || ''"))
		if not base_path.is_empty() and pathname.begins_with(base_path):
			pathname = pathname.substr(base_path.length())
			if pathname.is_empty():
				pathname = "/"
		return pathname + search


func _format_browser_url(url: String) -> String:
	var normalized := url if url.begins_with("/") else "/" + url
	if mode == Mode.HASH:
		return "#" + normalized
	if base_path.is_empty():
		return normalized
	if normalized == "/":
		return base_path + "/"
	return base_path + normalized


func push_url(url: String) -> void:
	if not _is_web:
		return
	var hist := JavaScriptBridge.get_interface("history")
	if hist == null:
		return
	hist.pushState(null, "", _format_browser_url(url))


func replace_url(url: String) -> void:
	if not _is_web:
		return
	var hist := JavaScriptBridge.get_interface("history")
	if hist == null:
		return
	hist.replaceState(null, "", _format_browser_url(url))


func go_back() -> void:
	if not _is_web:
		return
	var hist := JavaScriptBridge.get_interface("history")
	if hist != null:
		hist.back()


func dispose() -> void:
	if not _is_web or _listener_cb == null:
		return
	var win := JavaScriptBridge.get_interface("window")
	if win != null:
		win.removeEventListener("popstate", _listener_cb)
		if mode == Mode.HASH:
			win.removeEventListener("hashchange", _listener_cb)
	_listener_cb = null
