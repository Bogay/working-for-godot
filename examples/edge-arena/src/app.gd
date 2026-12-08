extends RefCounted

const AppRouter = preload("res://wfg/router/app_router.gd")
const RouteContext = preload("res://wfg/router/route_context.gd")
const HttpResponse = preload("res://wfg/router/http_response.gd")


## Portable Hono-style API & routing table for Edge Arena.
## Runs on Cloudflare Workers (via WfgWorkersAdapter) and can be tested
## directly in headless Godot via `create_app().request(...)`.
static func create_app() -> AppRouter:
	var app := AppRouter.new()

	app.on_get("/api/health", func(c: RouteContext) -> HttpResponse:
		return c.json({
			"ok": true,
			"app": "edge-arena",
			"runtime": "godot-4.7-workers-wasm",
			"router": "wfg-gdscript",
		})
	)

	# Redirect /play -> /play/ (preserving query string like ?room=arena-1)
	app.on_get("/play", func(c: RouteContext) -> HttpResponse:
		var q_idx := c.req.url.find("?")
		var suffix := c.req.url.substr(q_idx) if q_idx != -1 else ""
		return c.redirect("/play/" + suffix, 302)
	)

	# Spectator HTML page is served from the JS-bundled static HTML asset
	app.on_get("/", func(c: RouteContext) -> HttpResponse:
		return c.pass_through()
	)

	# Godot Multiplayer WebSocket -> GodotActor DO
	app.on_ws("/room/:id", func(c: RouteContext) -> HttpResponse:
		return c.actor("GODOT_ACTOR", c.param("id"), { "defaultName": "arena-1" })
	)

	# Browser Spectator WebSocket -> GodotActor DO
	app.on_ws("/spectate/:id", func(c: RouteContext) -> HttpResponse:
		return c.actor("GODOT_ACTOR", c.param("id"), { "defaultName": "arena-1" })
	)

	# Actor REST snapshot & control endpoints -> GodotActor DO
	app.on_all("/api/room/:id", func(c: RouteContext) -> HttpResponse:
		return c.actor("GODOT_ACTOR", c.param("id"), { "defaultName": "arena-1" })
	)
	app.on_all("/api/room/:id/*rest", func(c: RouteContext) -> HttpResponse:
		return c.actor("GODOT_ACTOR", c.param("id"), { "defaultName": "arena-1" })
	)

	app.not_found(func(c: RouteContext) -> HttpResponse:
		return c.json({
			"ok": false,
			"error": "Not Found",
			"path": c.req.path,
		}, 404)
	)

	return app
