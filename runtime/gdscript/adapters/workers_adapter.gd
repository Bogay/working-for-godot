class_name WfgWorkersAdapter
extends RefCounted

## Bridges a portable WfgRouter to Cloudflare Workers' CFRequest / CFResponse
## entrypoint (`worker.gd`) and encodes Actor / Asset directives via the
## `x-wfg-directive` header for `runtime/src/worker.js`.

const HttpRequest = preload("../router/http_request.gd")
const HttpResponse = preload("../router/http_response.gd")
const AppRouter = preload("../router/app_router.gd")

const DIRECTIVE_HEADER := "x-wfg-directive"

var router: AppRouter
var default_env: Dictionary = {}


func _init(p_router: AppRouter, p_env: Dictionary = {}) -> void:
	router = p_router
	default_env = p_env


## Invoked from `worker.gd`:
##   func fetch(request: CFRequest) -> CFResponse:
##       return _adapter.fetch(request)
func fetch(cf_request: Variant) -> Variant:
	var method := String(cf_request.get("method")) if cf_request != null else "GET"
	var url := String(cf_request.get("url")) if cf_request != null else "/"
	var body := String(cf_request.get("body")) if cf_request != null else ""
	var headers: Dictionary = {}
	if cf_request != null and cf_request.has_method("get_headers"):
		var raw_headers: Variant = cf_request.call("get_headers")
		if raw_headers is Dictionary:
			headers = raw_headers

	var req := HttpRequest.new(method, url, body, headers, cf_request)
	var res := router.fetch(req, default_env)
	return to_cf_response(res)


## Converts a WfgHttpResponse into a native CFResponse when running inside
## godot_workers.wasm, or a plain Dictionary when running in standard headless Godot.
static func to_cf_response(res: HttpResponse) -> Variant:
	var out_status := res.status
	var out_body := res.body
	var out_headers := res.headers.duplicate(true)

	if res.kind != "response":
		out_status = 200
		out_headers[DIRECTIVE_HEADER] = res.kind
		out_headers["content-type"] = "application/json; charset=utf-8"
		out_body = JSON.stringify(res.meta)

	if ClassDB.class_exists("CFResponse"):
		var cf_res: Variant = ClassDB.instantiate("CFResponse")
		cf_res.call("set_status", out_status)
		cf_res.call("set_body", out_body)
		for k in out_headers:
			cf_res.call("set_header", String(k), String(out_headers[k]))
		return cf_res

	return {
		"status": out_status,
		"headers": out_headers,
		"body": out_body,
	}
