class_name WfgRouter
extends RefCounted

## Hono-style, runtime-agnostic GDScript router.
##
## One API codebase built on WfgRouter can run on:
##  - Cloudflare Workers (via WfgWorkersAdapter + worker.js directive shim)
##  - Dedicated Godot servers (via a TCPServer/WebSocketPeer adapter)
##  - Actor-local HTTP handlers (via handle_json_request)
##  - In-memory unit tests (via app.request("/api/health"))

const RouteMatch = preload("route_match.gd")
const RouteLocation = preload("route_location.gd")
const HttpRequest = preload("http_request.gd")
const HttpResponse = preload("http_response.gd")
const RouteContext = preload("route_context.gd")

# Array of { "method": String, "pattern": String, "location_cls": Script, "handler": Callable }
var _routes: Array = []
# Array of { "pattern": String, "handler": Callable }
var _middlewares: Array = []
var _not_found_handler: Callable = Callable()
var _error_handler: Callable = Callable()


func on(method: String, pattern_or_location: Variant, handler: Callable) -> RefCounted:
	var resolved := _resolve_pattern(pattern_or_location)
	_routes.append({
		"method": method.to_upper(),
		"pattern": String(resolved["pattern"]),
		"location_cls": resolved["location_cls"],
		"handler": handler,
	})
	return self


func on_get(pattern_or_location: Variant, handler: Callable) -> RefCounted:
	return on("GET", pattern_or_location, handler)


func on_post(pattern_or_location: Variant, handler: Callable) -> RefCounted:
	return on("POST", pattern_or_location, handler)


func on_put(pattern_or_location: Variant, handler: Callable) -> RefCounted:
	return on("PUT", pattern_or_location, handler)


func on_patch(pattern_or_location: Variant, handler: Callable) -> RefCounted:
	return on("PATCH", pattern_or_location, handler)


func on_delete(pattern_or_location: Variant, handler: Callable) -> RefCounted:
	return on("DELETE", pattern_or_location, handler)


func on_options(pattern_or_location: Variant, handler: Callable) -> RefCounted:
	return on("OPTIONS", pattern_or_location, handler)


func on_head(pattern_or_location: Variant, handler: Callable) -> RefCounted:
	return on("HEAD", pattern_or_location, handler)


func on_ws(pattern_or_location: Variant, handler: Callable) -> RefCounted:
	return on("WS", pattern_or_location, handler)


func on_all(pattern_or_location: Variant, handler: Callable) -> RefCounted:
	return on("*", pattern_or_location, handler)


## Registers onion-style middleware: func(c: WfgRouteContext, next: Callable) -> WfgHttpResponse.
## Call as use(handler) for all paths, or use("/api/*", handler) for a scoped pattern.
func use(pattern_or_handler: Variant, handler: Variant = null) -> RefCounted:
	if pattern_or_handler is Callable:
		_middlewares.append({
			"pattern": "*",
			"handler": pattern_or_handler,
		})
	elif handler is Callable:
		_middlewares.append({
			"pattern": String(pattern_or_handler),
			"handler": handler,
		})
	return self


## Mounts a child WfgRouter under `prefix` (copies its routes and scoped middlewares).
func route(prefix: String, sub_router: RefCounted) -> RefCounted:
	if sub_router == null:
		return self
	var norm_prefix := RouteMatch.normalize_path(prefix)
	for mw in sub_router._middlewares:
		var mw_pat := String(mw["pattern"])
		var joined_mw := norm_prefix + "/*" if (mw_pat == "*" or mw_pat == "/*") else RouteMatch.join_paths(norm_prefix, mw_pat)
		_middlewares.append({
			"pattern": joined_mw,
			"handler": mw["handler"],
		})
	for r in sub_router._routes:
		_routes.append({
			"method": r["method"],
			"pattern": RouteMatch.join_paths(norm_prefix, String(r["pattern"])),
			"location_cls": r["location_cls"],
			"handler": r["handler"],
		})
	return self


## Convenience sugar for mounting an Actor binding on both WebSocket and HTTP routes.
## Example: app.mount_actor("/actor/:id", "GODOT_ACTOR", { "auth": "default", "strip_prefix": true })
## Matches both `/actor/:id` and `/actor/:id/*rest`.
func mount_actor(pattern: String, binding: String, opts: Dictionary = {}) -> RefCounted:
	var id_param := String(opts.get("id_param", "id"))
	var strip_prefix := bool(opts.get("strip_prefix", false))
	var forward_opts := opts.duplicate(true)
	forward_opts.erase("id_param")
	forward_opts.erase("strip_prefix")

	var base_handler := func(c: RouteContext) -> HttpResponse:
		var call_opts := forward_opts.duplicate(true)
		if strip_prefix:
			call_opts["rewrite_path"] = "/"
		return c.actor(binding, c.param(id_param), call_opts)

	var sub_handler := func(c: RouteContext) -> HttpResponse:
		var call_opts := forward_opts.duplicate(true)
		if strip_prefix:
			var rest := c.param("rest")
			call_opts["rewrite_path"] = "/" + rest if not rest.begins_with("/") else rest
		return c.actor(binding, c.param(id_param), call_opts)

	var norm_pat := RouteMatch.normalize_path(pattern)
	on_ws(norm_pat, base_handler)
	on_all(norm_pat, base_handler)
	on_ws(norm_pat + "/*rest", sub_handler)
	on_all(norm_pat + "/*rest", sub_handler)
	return self


func not_found(handler: Callable) -> RefCounted:
	_not_found_handler = handler
	return self


func on_error(handler: Callable) -> RefCounted:
	_error_handler = handler
	return self


func fetch(req: HttpRequest, env: Dictionary = {}) -> HttpResponse:
	var ctx := RouteContext.new(req, env)
	var matched_route: Dictionary = {}
	var matched_result: RouteMatch = null

	for r in _routes:
		var rm: String = String(r["method"])
		if rm != "*" and rm != req.method:
			continue
		var m := RouteMatch.match_pattern(String(r["pattern"]), req.url)
		if m != null:
			matched_route = r
			matched_result = m
			break

	if matched_result != null:
		ctx.params = matched_result.params
		ctx.query_params = matched_result.query
		var loc_cls: Variant = matched_route.get("location_cls", null)
		if loc_cls is Script:
			if loc_cls.has_method("from_match"):
				ctx.location = loc_cls.call("from_match", loc_cls, matched_result)
			else:
				ctx.location = RouteLocation.from_match(loc_cls, matched_result)

	# Collect matching middleware chain
	var chain: Array = []
	for mw in _middlewares:
		if _match_middleware(String(mw["pattern"]), req.url):
			chain.append(mw["handler"])

	var final_handler := func() -> HttpResponse:
		if not matched_route.is_empty():
			var res: Variant = matched_route["handler"].call(ctx)
			return _coerce_response(ctx, res)
		if _not_found_handler.is_valid():
			var nf_res: Variant = _not_found_handler.call(ctx)
			return _coerce_response(ctx, nf_res)
		return ctx.json({ "ok": false, "error": "Not Found", "path": req.path }, 404)

	var response: HttpResponse = _run_chain(chain, 0, ctx, final_handler)
	if response.is_error and _error_handler.is_valid():
		var err_res: Variant = _error_handler.call(response, ctx)
		response = _coerce_response(ctx, err_res)
	return response


## Hono-style in-memory test helper: app.request("/api/health", { "method": "POST", "body": ... })
func request(path_or_url: String, opts: Dictionary = {}) -> HttpResponse:
	var method := String(opts.get("method", "GET"))
	var raw_body: Variant = opts.get("body", "")
	var body_str: String = raw_body if raw_body is String else JSON.stringify(raw_body)
	var headers: Dictionary = opts.get("headers", {}) if opts.get("headers", {}) is Dictionary else {}
	var env: Dictionary = opts.get("env", {}) if opts.get("env", {}) is Dictionary else {}
	var req := HttpRequest.new(method, path_or_url, body_str, headers)
	return fetch(req, env)


## Convenience bridge for Actor-local HTTP handlers (`httpMethod: "on_http_fetch"`).
func handle_json_request(req_json: String, env: Dictionary = {}) -> String:
	var req := HttpRequest.from_json(req_json)
	var res := fetch(req, env)
	return JSON.stringify(res.to_dict())


static func _match_middleware(pattern: String, raw_url: String) -> bool:
	if pattern == "*" or pattern == "/*":
		return true
	return RouteMatch.match_pattern(pattern, raw_url) != null


static func _run_chain(chain: Array, idx: int, ctx: RouteContext, final_handler: Callable) -> HttpResponse:
	if idx >= chain.size():
		return final_handler.call()
	var mw_handler: Callable = chain[idx]
	var next_fn := func() -> HttpResponse:
		return _run_chain(chain, idx + 1, ctx, final_handler)
	var res: Variant = mw_handler.call(ctx, next_fn)
	return _coerce_response(ctx, res)


static func _coerce_response(ctx: RouteContext, res: Variant) -> HttpResponse:
	if res is HttpResponse:
		return ctx._apply_pending(res)
	if res is String:
		return ctx.text(res)
	if res is Dictionary or res is Array:
		return ctx.json(res)
	return ctx.empty(204)


static func _resolve_pattern(pattern_or_location: Variant) -> Dictionary:
	if pattern_or_location is Script:
		var inst: Variant = pattern_or_location.new()
		var pat := "/"
		if inst != null and inst.has_method("get_pattern"):
			pat = String(inst.call("get_pattern"))
		return { "pattern": pat, "location_cls": pattern_or_location }
	return { "pattern": String(pattern_or_location), "location_cls": null }
