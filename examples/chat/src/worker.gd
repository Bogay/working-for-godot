extends Object


func fetch(request: CFRequest) -> CFResponse:
	if request.url.ends_with("/api/health"):
		return CFResponse.json({
			"ok": true,
			"app": "godot-workers-chat",
			"runtime": "godot-4.7-workers-wasm",
			"event_driven": true,
		})

	return CFResponse.json({
		"ok": false,
		"error": "Not Found",
		"url": request.url,
	}, 404)
