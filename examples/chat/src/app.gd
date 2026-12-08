extends RefCounted

const AppRouter = preload("res://wfg/router/app_router.gd")
const RouteContext = preload("res://wfg/router/route_context.gd")
const HttpResponse = preload("res://wfg/router/http_response.gd")


static func _sha256(data: PackedByteArray) -> PackedByteArray:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(data)
	return ctx.finish()


static func _hmac_sha256(key: PackedByteArray, msg: PackedByteArray) -> PackedByteArray:
	var k := _sha256(key) if key.size() > 64 else key.duplicate()
	while k.size() < 64:
		k.append(0)
	var ipad := PackedByteArray()
	var opad := PackedByteArray()
	ipad.resize(64)
	opad.resize(64)
	for i in range(64):
		ipad[i] = k[i] ^ 0x36
		opad[i] = k[i] ^ 0x5c
	var inner := ipad.duplicate()
	inner.append_array(msg)
	var outer := opad.duplicate()
	outer.append_array(_sha256(inner))
	return _sha256(outer)


static func _base64url(bytes: PackedByteArray) -> String:
	return Marshalls.raw_to_base64(bytes).replace("+", "-").replace("/", "_").rstrip("=")


static func sign_jwt(payload: Dictionary, secret: String, ttl_sec: int = 3600) -> String:
	var now := int(Time.get_unix_time_from_system())
	var body := payload.duplicate(true)
	if not body.has("iat"):
		body["iat"] = now
	if not body.has("exp") and ttl_sec > 0:
		body["exp"] = now + ttl_sec
	var header_b64 := _base64url(JSON.stringify({ "alg": "HS256", "typ": "JWT" }).to_utf8_buffer())
	var payload_b64 := _base64url(JSON.stringify(body).to_utf8_buffer())
	var signing_input := "%s.%s" % [header_b64, payload_b64]
	var sig_b64 := _base64url(_hmac_sha256(secret.to_utf8_buffer(), signing_input.to_utf8_buffer()))
	return "%s.%s" % [signing_input, sig_b64]


static func _sanitize_name(raw: String) -> String:
	var trimmed := raw.strip_edges()
	var out := ""
	for i in range(trimmed.length()):
		var ch := trimmed.unicode_at(i)
		var ok := (ch >= 48 and ch <= 57) or (ch >= 65 and ch <= 90) or (ch >= 97 and ch <= 122) or ch == 32 or ch == 45 or ch == 95
		if ok:
			out += trimmed.substr(i, 1)
		if out.length() >= 24:
			break
	return out.strip_edges()


static func create_app() -> AppRouter:
	var app := AppRouter.new()

	app.on_get("/api/health", func(c: RouteContext) -> HttpResponse:
		return c.json({
			"ok": true,
			"app": "godot-workers-chat",
			"runtime": "godot-4.7-workers-wasm",
			"event_driven": true,
			"router": "wfg-gdscript",
		})
	)

	app.on_post("/api/login", func(c: RouteContext) -> HttpResponse:
		var body: Variant = c.json_body()
		if not (body is Dictionary):
			return c.json({ "ok": false, "error": "Invalid JSON body" }, 400)
		var raw_name := String(body.get("name", ""))
		var clean_name := _sanitize_name(raw_name)
		if clean_name.is_empty():
			return c.json({ "ok": false, "error": "Name is required" }, 400)
		var secret := String(c.env.get("JWT_SECRET", ""))
		if secret.is_empty() and ClassDB.class_exists("CFEnv"):
			secret = str(CFEnv.get_var("JWT_SECRET", ""))
		if secret.is_empty():
			return c.json({ "ok": false, "error": "JWT_SECRET not configured" }, 500)
		var token := sign_jwt({ "sub": clean_name, "role": "member" }, secret, 3600)
		return c.json({ "ok": true, "name": clean_name, "token": token })
	)

	app.on_ws("/room/:id", func(c: RouteContext) -> HttpResponse:
		return c.actor("GODOT_ACTOR", c.param("id"), { "defaultName": "lobby", "auth": "default" })
	)

	app.on_get("/api/room/:id", func(c: RouteContext) -> HttpResponse:
		return c.actor("GODOT_ACTOR", c.param("id"), { "defaultName": "lobby", "auth": "none" })
	)

	app.not_found(func(c: RouteContext) -> HttpResponse:
		return c.asset("/index.html", ["/api/"])
	)

	return app
