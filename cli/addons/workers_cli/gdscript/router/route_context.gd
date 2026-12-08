class_name WfgRouteContext
extends RefCounted

## Hono-style request/response context passed to route handlers and middleware.
## Supports HTML SSR and Godot SDUI via content-agnostic set_renderer() / render().

const HttpRequest = preload("http_request.gd")
const HttpResponse = preload("http_response.gd")
const RouteLocation = preload("route_location.gd")

var req: HttpRequest
var params: Dictionary = {}
var query_params: Dictionary = {}
var location: Variant = null
var env: Dictionary = {}

var _vars: Dictionary = {}
var _pending_headers: Dictionary = {}
var _default_status: int = 200
var _renderer: Callable = Callable()


func _init(
	p_req: HttpRequest,
	p_env: Dictionary = {},
	p_params: Dictionary = {},
	p_location: Variant = null
) -> void:
	req = p_req
	env = p_env
	params = p_params
	query_params = p_req.query if p_req != null else {}
	location = p_location


func param(name: String, default_value: String = "") -> String:
	return String(params.get(name, default_value))


func query(name: String, default_value: String = "") -> String:
	return String(query_params.get(name, default_value))


func set_var(key: String, value: Variant) -> void:
	_vars[key] = value


func get_var(key: String, default_value: Variant = null) -> Variant:
	return _vars.get(key, default_value)


func header(name: String, value: String) -> RefCounted:
	_pending_headers[name.to_lower()] = value
	return self


func status(code: int) -> RefCounted:
	_default_status = code
	return self


func json_body() -> Variant:
	return req.json() if req != null else null


func body_as(data_cls: Script) -> Variant:
	var parsed: Variant = json_body()
	if not (parsed is Dictionary) or data_cls == null:
		return null
	if data_cls.has_method("create"):
		return data_cls.call("create", data_cls, parsed)
	var inst: Variant = data_cls.new()
	if inst == null:
		return null
	for prop in inst.get_property_list():
		var usage: int = int(prop.get("usage", 0))
		if (usage & PROPERTY_USAGE_SCRIPT_VARIABLE) == 0:
			continue
		var prop_name := String(prop.get("name", ""))
		if parsed.has(prop_name):
			inst.set(prop_name, RouteLocation._coerce_value(parsed[prop_name], int(prop.get("type", TYPE_NIL))))
	return inst


func _apply_pending(res: HttpResponse) -> HttpResponse:
	for k in _pending_headers:
		if not res.headers.has(k):
			res.headers[k] = _pending_headers[k]
	return res


func json(data: Variant, status_code: int = -1) -> HttpResponse:
	var code := _default_status if status_code < 0 else status_code
	return _apply_pending(HttpResponse.json(data, code))


func text(body: String, status_code: int = -1) -> HttpResponse:
	var code := _default_status if status_code < 0 else status_code
	return _apply_pending(HttpResponse.text(body, code))


func html(body: String, status_code: int = -1) -> HttpResponse:
	var code := _default_status if status_code < 0 else status_code
	return _apply_pending(HttpResponse.html(body, code))


func empty(status_code: int = 204) -> HttpResponse:
	return _apply_pending(HttpResponse.empty(status_code))


func redirect(target: String, status_code: int = 302) -> HttpResponse:
	return _apply_pending(HttpResponse.redirect(target, status_code))


func error(status_code: int, message: String, extra: Dictionary = {}) -> HttpResponse:
	return _apply_pending(HttpResponse.error_response(status_code, message, extra))


## Registers a layout/shell renderer callable: func(content: Variant, props: Dictionary) -> WfgHttpResponse.
## Works for both HTML SSR layouts and Godot SDUI (SduiNode) shells.
func set_renderer(renderer: Callable) -> void:
	_renderer = renderer


## Renders `content` through the registered renderer, or falls back cleanly:
##  - String -> html()
##  - Object with to_dict() (e.g. SduiNode / DataClass) -> json(content.to_dict())
##  - Dictionary / Array / other -> json(content)
func render(content: Variant, props: Dictionary = {}) -> HttpResponse:
	if _renderer.is_valid():
		var res: Variant = _renderer.call(content, props)
		if res is HttpResponse:
			return _apply_pending(res)
		if res is String:
			return html(res)
		return json(res)
	if content is String:
		return html(content)
	if content is Object and content.has_method("to_dict"):
		return json(content.call("to_dict"))
	return json(content)


## Portable Actor forwarding directive:
##  - WorkersAdapter -> Durable Object stub.fetch(request)
##  - DedicatedAdapter -> in-process Actor Node
## Supported opts:
##  - rewrite_path: String (rewrite URL pathname before forwarding to Actor)
##  - auth: String (auth preset key, e.g. "default" or "none")
##  - defaultName: String (fallback actor name)
func actor(binding: String, actor_name: String, opts: Dictionary = {}) -> HttpResponse:
	return HttpResponse.actor_directive(binding, actor_name, opts)


## Portable static asset / SPA fallback directive.
func asset(index_path: String = "/index.html", exclude_prefixes: Array = ["/api/"]) -> HttpResponse:
	return HttpResponse.asset_directive(index_path, exclude_prefixes)


## Pass request through to the outer host / next JS handler.
func pass_through() -> HttpResponse:
	return HttpResponse.pass_through()
