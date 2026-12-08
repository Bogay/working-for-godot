extends SceneTree

const RouteMatch = preload("../router/route_match.gd")
const RouteLocation = preload("../router/route_location.gd")
const HttpRequest = preload("../router/http_request.gd")
const HttpResponse = preload("../router/http_response.gd")
const RouteContext = preload("../router/route_context.gd")
const AppRouter = preload("../router/app_router.gd")
const WorkersAdapter = preload("../adapters/workers_adapter.gd")
const DedicatedAdapter = preload("../adapters/dedicated_adapter.gd")

var _passed := 0
var _failed := 0


class ActorLocation extends RouteLocation:
	var id: String = "default"
	var tab: String = "poll"
	var page: int = 1

	func get_pattern() -> String:
		return "/actor/:id"


class FakeSduiNode extends RefCounted:
	var title: String = ""

	func _init(p_title: String) -> void:
		title = p_title

	func to_dict() -> Dictionary:
		return { "type": "label", "props": { "text": title } }


class MockCFRequest extends RefCounted:
	var method: String = "GET"
	var url: String = "/"
	var body: String = ""

	func _init(p_method: String, p_url: String, p_body: String = "") -> void:
		method = p_method
		url = p_url
		body = p_body


func _assert_eq(actual: Variant, expected: Variant, label: String) -> void:
	if actual == expected:
		_passed += 1
	else:
		_failed += 1
		printerr("FAIL [%s]: expected=%s actual=%s" % [label, str(expected), str(actual)])


func _assert_true(cond: bool, label: String) -> void:
	if cond:
		_passed += 1
	else:
		_failed += 1
		printerr("FAIL [%s]: expected true" % label)


func _init() -> void:
	_test_route_match_and_location()
	_test_router_core_middleware_and_subrouter()
	_test_mount_actor_and_directives()
	_test_ssr_and_sdui_renderers()
	_test_workers_adapter_and_actor_json()
	_test_dedicated_adapter()

	print("WfgRouter GDScript tests: %d passed, %d failed" % [_passed, _failed])
	quit(0 if _failed == 0 else 1)


func _test_route_match_and_location() -> void:
	var m := RouteMatch.match_pattern("/actor/:id/*rest", "https://example.com/actor/arena-1/bots/add?count=3")
	_assert_true(m != null, "matches full URL with param + wildcard")
	_assert_eq(m.params.get("id", ""), "arena-1", "extracts :id")
	_assert_eq(m.params.get("rest", ""), "bots/add", "extracts *rest")
	_assert_eq(m.query.get("count", ""), "3", "extracts query")

	var loc_match := RouteMatch.match_pattern("/actor/:id", "/actor/board-7?tab=tasks&page=4")
	var loc: ActorLocation = RouteLocation.from_match(ActorLocation, loc_match)
	_assert_eq(loc.id, "board-7", "hydrates string path param")
	_assert_eq(loc.tab, "tasks", "hydrates string query param")
	_assert_eq(loc.page, 4, "coerces int query param")
	_assert_eq(loc.to_url(), "/actor/board-7?page=4&tab=tasks", "formats typed location back to URL")


func _test_router_core_middleware_and_subrouter() -> void:
	var app := AppRouter.new()
	var trace: Array = []

	app.use(func(c: RouteContext, next: Callable) -> HttpResponse:
		trace.append("mw1:before")
		c.set_var("request_id", "req-42")
		var res: HttpResponse = next.call()
		res.set_header("x-request-id", str(c.get_var("request_id")))
		trace.append("mw1:after")
		return res
	)

	app.on_get(ActorLocation, func(c: RouteContext) -> HttpResponse:
		var loc: ActorLocation = c.location
		return c.json({ "id": loc.id, "tab": loc.tab, "page": loc.page, "env": c.env.get("STAGE", "") })
	)

	var api := AppRouter.new()
	api.use(func(c: RouteContext, next: Callable) -> HttpResponse:
		c.header("x-api", "v1")
		return next.call()
	)
	api.on_post("/echo", func(c: RouteContext) -> HttpResponse:
		var body: Variant = c.json_body()
		if not (body is Dictionary) or not body.has("msg"):
			return c.error(400, "msg required")
		return c.json({ "echo": body["msg"] }, 201)
	)
	app.route("/api", api)

	app.on_error(func(err_res: HttpResponse, c: RouteContext) -> HttpResponse:
		return c.json({ "handled": true, "message": err_res.meta.get("error", "") }, err_res.status)
	)

	# Typed RouteLocation dispatch + middleware + env
	var r1 := app.request("/actor/alpha?page=2", { "env": { "STAGE": "prod" } })
	_assert_eq(r1.status, 200, "RouteLocation status 200")
	_assert_eq(r1.get_header("x-request-id"), "req-42", "middleware sets response header")
	_assert_eq(trace, ["mw1:before", "mw1:after"], "onion middleware order")
	var d1: Dictionary = JSON.parse_string(r1.body)
	_assert_eq(d1["id"], "alpha", "typed location id")
	_assert_eq(int(d1["page"]), 2, "typed location coerced page")
	_assert_eq(d1["env"], "prod", "c.env passed through")

	# Sub-router + POST JSON body
	var r2 := app.request("/api/echo", { "method": "POST", "body": { "msg": "hello" } })
	_assert_eq(r2.status, 201, "sub-router POST status 201")
	_assert_eq(r2.get_header("x-api"), "v1", "sub-router scoped middleware header")
	_assert_eq(JSON.parse_string(r2.body)["echo"], "hello", "sub-router JSON echo")

	# on_error hook
	var r3 := app.request("/api/echo", { "method": "POST", "body": {} })
	_assert_eq(r3.status, 400, "error status 400")
	var d3: Dictionary = JSON.parse_string(r3.body)
	_assert_eq(d3["handled"], true, "on_error ran")
	_assert_eq(d3["message"], "msg required", "on_error received error message")


func _test_mount_actor_and_directives() -> void:
	var app := AppRouter.new()
	app.mount_actor("/actor/:id", "GODOT_ACTOR", { "auth": "default", "strip_prefix": true })
	app.not_found(func(c: RouteContext) -> HttpResponse:
		return c.asset("/index.html", ["/api/"])
	)

	var ws_res := app.request("/actor/arena-1", { "method": "WS" })
	_assert_eq(ws_res.kind, "actor", "WS route produces actor directive")
	_assert_eq(ws_res.meta["binding"], "GODOT_ACTOR", "actor binding")
	_assert_eq(ws_res.meta["name"], "arena-1", "actor name")
	_assert_eq(ws_res.meta["rewrite_path"], "/", "strip_prefix rewrites base path to /")

	var sub_res := app.request("/actor/arena-1/bots/add", { "method": "POST" })
	_assert_eq(sub_res.kind, "actor", "sub-path produces actor directive")
	_assert_eq(sub_res.meta["rewrite_path"], "/bots/add", "strip_prefix rewrites sub-path")

	var spa_res := app.request("/play/lobby")
	_assert_eq(spa_res.kind, "asset", "not_found produces asset directive")
	_assert_eq(spa_res.meta["indexPath"], "/index.html", "asset indexPath")


func _test_ssr_and_sdui_renderers() -> void:
	var app := AppRouter.new()

	# HTML SSR layout middleware
	app.use("/pages/*", func(c: RouteContext, next: Callable) -> HttpResponse:
		c.set_renderer(func(content: Variant, props: Dictionary = {}) -> HttpResponse:
			var title := HttpResponse.escape_html(str(props.get("title", "App")))
			return c.html("<html><head><title>%s</title></head><body>%s</body></html>" % [title, str(content)])
		)
		return next.call()
	)
	app.on_get("/pages/hello", func(c: RouteContext) -> HttpResponse:
		return c.render("<h1>Hi</h1>", { "title": "<Arena & Co>" })
	)

	# SDUI layout middleware
	app.use("/sdui/*", func(c: RouteContext, next: Callable) -> HttpResponse:
		c.set_renderer(func(content: Variant, props: Dictionary = {}) -> HttpResponse:
			return c.json({
				"shell": "board",
				"version": props.get("version", 1),
				"tree": content.to_dict(),
			})
		)
		return next.call()
	)
	app.on_get("/sdui/board", func(c: RouteContext) -> HttpResponse:
		return c.render(FakeSduiNode.new("Live Poll"), { "version": 3 })
	)

	# Default render fallback (no custom renderer)
	app.on_get("/raw-sdui", func(c: RouteContext) -> HttpResponse:
		return c.render(FakeSduiNode.new("Direct"))
	)

	var html_res := app.request("/pages/hello")
	_assert_eq(html_res.get_header("content-type"), "text/html; charset=utf-8", "HTML SSR content-type")
	_assert_true(html_res.body.contains("&lt;Arena &amp; Co&gt;"), "HTML escaping works")
	_assert_true(html_res.body.contains("<body><h1>Hi</h1></body>"), "HTML layout wraps content")

	var sdui_res := app.request("/sdui/board")
	var sdui_json: Dictionary = JSON.parse_string(sdui_res.body)
	_assert_eq(sdui_json["shell"], "board", "SDUI layout shell")
	_assert_eq(int(sdui_json["version"]), 3, "SDUI layout props")
	_assert_eq(sdui_json["tree"]["props"]["text"], "Live Poll", "SDUI AST serialized")

	var raw_res := app.request("/raw-sdui")
	_assert_eq(JSON.parse_string(raw_res.body)["props"]["text"], "Direct", "default render serializes to_dict()")


func _test_workers_adapter_and_actor_json() -> void:
	var app := AppRouter.new()
	app.on_get("/ping", func(c: RouteContext) -> HttpResponse:
		return c.json({ "pong": true })
	)
	app.on_ws("/actor/:id", func(c: RouteContext) -> HttpResponse:
		return c.actor("GODOT_ACTOR", c.param("id"), { "auth": "default" })
	)

	var adapter := WorkersAdapter.new(app)
	var ping_out: Dictionary = adapter.fetch(MockCFRequest.new("GET", "https://example.com/ping"))
	_assert_eq(int(ping_out["status"]), 200, "WorkersAdapter normal status")
	_assert_eq(JSON.parse_string(ping_out["body"])["pong"], true, "WorkersAdapter normal JSON body")

	var ws_out: Dictionary = adapter.fetch(MockCFRequest.new("WS", "https://example.com/actor/room-9"))
	_assert_eq(ws_out["headers"]["x-wfg-directive"], "actor", "WorkersAdapter encodes directive header")
	var meta: Dictionary = JSON.parse_string(ws_out["body"])
	_assert_eq(meta["binding"], "GODOT_ACTOR", "WorkersAdapter directive binding")
	_assert_eq(meta["name"], "room-9", "WorkersAdapter directive name")

	# Actor-local JSON request helper (for httpMethod: "on_http_fetch")
	var actor_res_str := app.handle_json_request(JSON.stringify({ "method": "GET", "url": "https://do.internal/ping" }))
	var actor_res: Dictionary = JSON.parse_string(actor_res_str)
	_assert_eq(int(actor_res["status"]), 200, "handle_json_request status")
	_assert_eq(JSON.parse_string(actor_res["body"])["pong"], true, "handle_json_request body")


class FakeDedicatedActor extends RefCounted:
	var actor_name: String = ""
	var hits: int = 0

	func _init(p_name: String) -> void:
		actor_name = p_name

	func on_http_fetch(req_json: String) -> String:
		hits += 1
		var req: Dictionary = JSON.parse_string(req_json)
		return JSON.stringify({
			"status": 200,
			"body": { "actor": actor_name, "path": req.get("path", ""), "hits": hits },
		})


func _test_dedicated_adapter() -> void:
	var app := AppRouter.new()
	app.mount_actor("/actor/:id", "GAME_ACTOR", { "strip_prefix": true })
	app.on_get("/health", func(c: RouteContext) -> HttpResponse:
		return c.json({ "ok": true })
	)

	var adapter := DedicatedAdapter.new(app)
	adapter.register_actor("GAME_ACTOR", func(actor_name: String):
		return FakeDedicatedActor.new(actor_name)
	)

	# Actor routing + stateful reuse + path rewrite
	var r1 := adapter.handle_request(HttpRequest.new("GET", "/actor/arena-1/state"))
	_assert_eq(r1.status, 200, "DedicatedAdapter actor dispatch status")
	var d1: Dictionary = JSON.parse_string(r1.body)
	_assert_eq(d1["actor"], "arena-1", "DedicatedAdapter resolves actor name")
	_assert_eq(d1["path"], "/state", "DedicatedAdapter rewrites path")
	_assert_eq(int(d1["hits"]), 1, "DedicatedAdapter first hit")

	var r2 := adapter.handle_request(HttpRequest.new("POST", "/actor/arena-1/reset"))
	var d2: Dictionary = JSON.parse_string(r2.body)
	_assert_eq(int(d2["hits"]), 2, "DedicatedAdapter reuses same actor instance")
	_assert_eq(d2["path"], "/reset", "DedicatedAdapter rewrites second path")

	# HTTP/1.1 wire parsing & formatting
	var parsed := DedicatedAdapter.parse_http1_request("POST /health?v=1 HTTP/1.1\r\nHost: localhost\r\nX-Test: yes\r\n\r\n{\"a\":1}")
	_assert_eq(parsed.method, "POST", "HTTP/1.1 method")
	_assert_eq(parsed.path, "/health", "HTTP/1.1 path")
	_assert_eq(parsed.header("x-test"), "yes", "HTTP/1.1 header")
	_assert_eq(parsed.body, "{\"a\":1}", "HTTP/1.1 body")

	var wire := DedicatedAdapter.format_http1_response(HttpResponse.text("hi", 200)).get_string_from_utf8()
	_assert_true(wire.begins_with("HTTP/1.1 200 OK\r\n"), "HTTP/1.1 status line")
	_assert_true(wire.ends_with("\r\n\r\nhi"), "HTTP/1.1 body")
