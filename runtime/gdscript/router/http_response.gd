class_name WfgHttpResponse
extends RefCounted

## Runtime-agnostic HTTP response and adapter routing directive.
##
## `kind` is one of:
##  - "response" : normal HTTP response (status, headers, body)
##  - "actor"    : forward request / WebSocket to an Actor (DO on Workers, Node on Dedicated)
##  - "asset"    : serve static asset / SPA fallback
##  - "next"     : pass through to host / outer handler

var status: int = 200
var headers: Dictionary = {}
var body: String = ""
var kind: String = "response"
var meta: Dictionary = {}
var is_error: bool = false


func _init(
	p_body: String = "",
	p_status: int = 200,
	p_headers: Dictionary = {},
	p_kind: String = "response",
	p_meta: Dictionary = {}
) -> void:
	body = p_body
	status = p_status
	kind = p_kind
	meta = p_meta.duplicate(true)
	for k in p_headers:
		headers[String(k).to_lower()] = str(p_headers[k])


func set_header(name: String, value: String) -> RefCounted:
	headers[name.to_lower()] = value
	return self


func get_header(name: String, default_value: String = "") -> String:
	return String(headers.get(name.to_lower(), default_value))


func to_dict() -> Dictionary:
	return {
		"status": status,
		"headers": headers.duplicate(true),
		"body": body,
	}


static func text(p_body: String, p_status: int = 200) -> RefCounted:
	return new(p_body, p_status, {
		"content-type": "text/plain; charset=utf-8",
	})


static func html(p_body: String, p_status: int = 200) -> RefCounted:
	return new(p_body, p_status, {
		"content-type": "text/html; charset=utf-8",
	})


static func json(data: Variant, p_status: int = 200) -> RefCounted:
	return new(JSON.stringify(data), p_status, {
		"content-type": "application/json; charset=utf-8",
	})


static func empty(p_status: int = 204) -> RefCounted:
	return new("", p_status)


static func redirect(location: String, p_status: int = 302) -> RefCounted:
	return new("", p_status, {
		"location": location,
	})


static func error_response(p_status: int, message: String, extra: Dictionary = {}) -> RefCounted:
	var payload := { "ok": false, "error": message }
	for k in extra:
		payload[k] = extra[k]
	var res = json(payload, p_status)
	res.is_error = true
	res.meta["error"] = message
	return res


static func actor_directive(binding: String, actor_name: String, opts: Dictionary = {}) -> RefCounted:
	var directive_meta := opts.duplicate(true)
	directive_meta["binding"] = binding
	directive_meta["name"] = actor_name
	return new("", 200, {}, "actor", directive_meta)


static func asset_directive(index_path: String = "/index.html", exclude_prefixes: Array = ["/api/"]) -> RefCounted:
	return new("", 200, {}, "asset", {
		"indexPath": index_path,
		"excludePrefixes": exclude_prefixes,
	})


static func pass_through() -> RefCounted:
	return new("", 200, {}, "next", {})


static func escape_html(raw: String) -> String:
	return (
		raw
		.replace("&", "&amp;")
		.replace("<", "&lt;")
		.replace(">", "&gt;")
		.replace("\"", "&quot;")
		.replace("'", "&#39;")
	)
