class_name WfgHttpRequest
extends RefCounted

## Runtime-agnostic HTTP/WebSocket request object.
## Constructed by platform adapters (WorkersAdapter, DedicatedAdapter, or
## in-memory AppRouter.request() tests).

const RouteMatch = preload("route_match.gd")

var method: String = "GET"
var url: String = "/"
var path: String = "/"
var query: Dictionary = {}
var headers: Dictionary = {}
var body: String = ""
var raw: Variant = null


func _init(
	p_method: String = "GET",
	p_url: String = "/",
	p_body: String = "",
	p_headers: Dictionary = {},
	p_raw: Variant = null
) -> void:
	method = p_method.to_upper()
	url = p_url if not p_url.is_empty() else "/"
	body = p_body
	raw = p_raw

	var parsed := RouteMatch.parse_url(url)
	path = String(parsed["path"])
	query = parsed["query"]

	for k in p_headers:
		headers[String(k).to_lower()] = str(p_headers[k])


func header(name: String, default_value: String = "") -> String:
	return String(headers.get(name.to_lower(), default_value))


func is_websocket() -> bool:
	return method == "WS" or header("upgrade").to_lower() == "websocket"


func json() -> Variant:
	if body.is_empty():
		return null
	return JSON.parse_string(body)


static func from_json(req_json: String) -> RefCounted:
	var parsed: Variant = JSON.parse_string(req_json)
	if not (parsed is Dictionary):
		return new("GET", "/")
	var d: Dictionary = parsed
	var req_url := str(d.get("url", d.get("path", "/")))
	var req_headers: Dictionary = d.get("headers", {}) if d.get("headers", {}) is Dictionary else {}
	return new(
		str(d.get("method", "GET")),
		req_url,
		str(d.get("body", "")),
		req_headers,
		d
	)
