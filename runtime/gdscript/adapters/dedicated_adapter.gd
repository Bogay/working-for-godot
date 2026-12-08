class_name WfgDedicatedAdapter
extends RefCounted

## Dedicated Godot Server adapter for WfgRouter.
##
## Runs the exact same portable WfgRouter app outside Cloudflare Workers:
##  - `c.actor(binding, name, opts)` resolves an in-process Actor instance
##    from a local registry (mirroring Durable Object idFromName semantics)
##  - `c.asset(index_path, exclude)` serves static files / SPA fallback from disk
##  - `listen(port)` / `poll()` runs a non-blocking HTTP/1.1 TCPServer loop

const HttpRequest = preload("../router/http_request.gd")
const HttpResponse = preload("../router/http_response.gd")
const AppRouter = preload("../router/app_router.gd")

const STATUS_REASONS := {
	200: "OK",
	201: "Created",
	204: "No Content",
	301: "Moved Permanently",
	302: "Found",
	304: "Not Modified",
	400: "Bad Request",
	401: "Unauthorized",
	403: "Forbidden",
	404: "Not Found",
	405: "Method Not Allowed",
	426: "Upgrade Required",
	500: "Internal Server Error",
}

const MIME_TYPES := {
	"html": "text/html; charset=utf-8",
	"js": "application/javascript; charset=utf-8",
	"mjs": "application/javascript; charset=utf-8",
	"css": "text/css; charset=utf-8",
	"json": "application/json; charset=utf-8",
	"wasm": "application/wasm",
	"png": "image/png",
	"jpg": "image/jpeg",
	"svg": "image/svg+xml",
	"ico": "image/x-icon",
	"txt": "text/plain; charset=utf-8",
}

var router: AppRouter
var env: Dictionary = {}
var static_dir: String = ""

# binding -> Callable(actor_name: String) -> Object
var _actor_factories: Dictionary = {}
# "binding:name" -> Object
var _actor_instances: Dictionary = {}

var _tcp := TCPServer.new()
var _clients: Array = [] # Array of { "peer": StreamPeerTCP, "buf": String }


func _init(p_router: AppRouter, p_env: Dictionary = {}, p_static_dir: String = "") -> void:
	router = p_router
	env = p_env
	static_dir = p_static_dir


func register_actor(binding: String, factory: Callable) -> RefCounted:
	_actor_factories[binding] = factory
	return self


func set_static_dir(dir_path: String) -> RefCounted:
	static_dir = dir_path
	return self


func get_or_create_actor(binding: String, actor_name: String, fallback: String = "default") -> Variant:
	var clean := _sanitize_actor_name(actor_name, fallback)
	var key := "%s:%s" % [binding, clean]
	if _actor_instances.has(key):
		return _actor_instances[key]
	if not _actor_factories.has(binding):
		return null
	var factory: Callable = _actor_factories[binding]
	var inst: Variant = factory.call(clean)
	_actor_instances[key] = inst
	return inst


func handle_request(req: HttpRequest) -> HttpResponse:
	var res: HttpResponse = router.fetch(req, env)
	if res.kind == "actor":
		return _dispatch_actor(req, res.meta)
	if res.kind == "asset":
		return _serve_asset(req, res.meta)
	if res.kind == "next":
		return HttpResponse.text("Not Found", 404)
	return res


func listen(port: int, bind_address: String = "127.0.0.1") -> Error:
	return _tcp.listen(port, bind_address)


func stop() -> void:
	for entry in _clients:
		var p: StreamPeerTCP = entry["peer"]
		p.disconnect_from_host()
	_clients.clear()
	_tcp.stop()


func poll() -> void:
	while _tcp.is_connection_available():
		var peer := _tcp.take_connection()
		if peer != null:
			_clients.append({ "peer": peer, "buf": "" })

	var remaining: Array = []
	for entry in _clients:
		var peer: StreamPeerTCP = entry["peer"]
		peer.poll()
		var st := peer.get_status()
		if st == StreamPeerTCP.STATUS_ERROR or st == StreamPeerTCP.STATUS_NONE:
			continue
		var avail := peer.get_available_bytes()
		if avail > 0:
			var chunk := peer.get_utf8_string(avail)
			entry["buf"] = String(entry["buf"]) + chunk

		var buf := String(entry["buf"])
		var header_end := buf.find("\r\n\r\n")
		if header_end == -1:
			remaining.append(entry)
			continue

		var req := parse_http1_request(buf)
		var content_len := int(req.header("content-length", "0"))
		var body_bytes_received := buf.substr(header_end + 4).to_utf8_buffer().size()
		if body_bytes_received < content_len:
			remaining.append(entry)
			continue

		var res := handle_request(req)
		peer.put_data(format_http1_response(res))
		peer.disconnect_from_host()
	_clients = remaining


func _dispatch_actor(req: HttpRequest, meta: Dictionary) -> HttpResponse:
	var binding := String(meta.get("binding", "GODOT_ACTOR"))
	var default_name := String(meta.get("defaultName", "default"))
	var name := String(meta.get("name", default_name))
	var actor: Variant = get_or_create_actor(binding, name, default_name)
	if actor == null:
		return HttpResponse.error_response(500, "Actor binding not registered: %s" % binding)

	var target_url := req.url
	var rewrite_path := String(meta.get("rewrite_path", ""))
	if not rewrite_path.is_empty():
		var q_idx := req.url.find("?")
		var suffix := req.url.substr(q_idx) if q_idx != -1 else ""
		var norm := rewrite_path if rewrite_path.begins_with("/") else "/" + rewrite_path
		target_url = norm + suffix

	var forwarded_req := HttpRequest.new(req.method, target_url, req.body, req.headers, req.raw)

	if actor is Object and actor.has_method("fetch"):
		var r: Variant = actor.call("fetch", forwarded_req)
		if r is HttpResponse:
			return r
	if actor is Object and actor.has_method("on_http_fetch"):
		var req_json := JSON.stringify({
			"method": forwarded_req.method,
			"url": forwarded_req.url,
			"path": forwarded_req.path,
			"headers": forwarded_req.headers,
			"body": forwarded_req.body,
		})
		var raw_out := String(actor.call("on_http_fetch", req_json))
		var parsed: Variant = JSON.parse_string(raw_out)
		if parsed is Dictionary and (parsed.has("body") or parsed.has("status")):
			var b: Variant = parsed.get("body", "")
			var body_str: String = b if b is String else JSON.stringify(b)
			var hdrs: Dictionary = parsed.get("headers", { "content-type": "application/json; charset=utf-8" })
			return HttpResponse.new(body_str, int(parsed.get("status", 200)), hdrs)
		return HttpResponse.new(raw_out, 200, { "content-type": "application/json; charset=utf-8" })

	return HttpResponse.error_response(501, "Actor does not implement fetch() or on_http_fetch()")


func _serve_asset(req: HttpRequest, meta: Dictionary) -> HttpResponse:
	if static_dir.is_empty() or req.method != "GET":
		return HttpResponse.text("Not Found", 404)

	var exclude: Array = meta.get("excludePrefixes", ["/api/"])
	for ex in exclude:
		if req.path.begins_with(String(ex)):
			return HttpResponse.text("Not Found", 404)

	var rel := req.path.trim_prefix("/")
	if rel.is_empty() or not rel.get_file().contains("."):
		rel = String(meta.get("indexPath", "/index.html")).trim_prefix("/")

	var full_path := static_dir.path_join(rel)
	if not FileAccess.file_exists(full_path):
		return HttpResponse.text("Not Found", 404)

	var ext := full_path.get_extension().to_lower()
	var mime := String(MIME_TYPES.get(ext, "application/octet-stream"))
	var content := FileAccess.get_file_as_string(full_path)
	return HttpResponse.new(content, 200, { "content-type": mime })


static func parse_http1_request(raw_http: String) -> HttpRequest:
	var header_end := raw_http.find("\r\n\r\n")
	var head := raw_http.substr(0, header_end) if header_end != -1 else raw_http
	var body := raw_http.substr(header_end + 4) if header_end != -1 else ""

	var lines := head.split("\r\n")
	if lines.is_empty():
		return HttpRequest.new("GET", "/")

	var req_parts := lines[0].split(" ")
	var method := req_parts[0] if req_parts.size() >= 1 else "GET"
	var url := req_parts[1] if req_parts.size() >= 2 else "/"

	var headers: Dictionary = {}
	for i in range(1, lines.size()):
		var colon := lines[i].find(":")
		if colon > 0:
			var k := lines[i].substr(0, colon).strip_edges().to_lower()
			var v := lines[i].substr(colon + 1).strip_edges()
			headers[k] = v

	return HttpRequest.new(method, url, body, headers)


static func format_http1_response(res: HttpResponse) -> PackedByteArray:
	var reason := String(STATUS_REASONS.get(res.status, "OK"))
	var body_bytes := res.body.to_utf8_buffer()
	var lines := PackedStringArray([
		"HTTP/1.1 %d %s" % [res.status, reason],
		"Content-Length: %d" % body_bytes.size(),
		"Connection: close",
	])
	for k in res.headers:
		lines.append("%s: %s" % [String(k), String(res.headers[k])])
	var head := "\r\n".join(lines) + "\r\n\r\n"
	var out := head.to_utf8_buffer()
	out.append_array(body_bytes)
	return out


static func _sanitize_actor_name(raw: String, fallback: String = "default") -> String:
	var out := ""
	for i in range(raw.length()):
		var ch := raw.unicode_at(i)
		var ok := (ch >= 48 and ch <= 57) or (ch >= 65 and ch <= 90) or (ch >= 97 and ch <= 122) or ch == 45 or ch == 95
		if ok:
			out += raw.substr(i, 1)
		if out.length() >= 32:
			break
	return out if not out.is_empty() else fallback
