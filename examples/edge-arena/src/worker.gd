extends Object

func fetch(request: CFRequest) -> CFResponse:
	return CFResponse.json({
		"ok": true,
		"message": "Hello from GDScript on Cloudflare Workers!",
		"method": request.method,
		"url": request.url,
	})
