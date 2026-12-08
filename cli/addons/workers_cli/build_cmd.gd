class_name WorkersBuildCmd
extends RefCounted

const EMBEDDED_RUNTIME_DIR := "res://addons/workers_cli/runtime"
const EMBEDDED_RUNTIME_FILES := [
	"index.js",
	"worker.js",
	"durable_object.js",
	"host_bridge.js",
	"auth.js",
]
const EMBEDDED_ROUTER_DIR := "res://addons/workers_cli/gdscript"
const EMBEDDED_ROUTER_FILES := [
	"router/route_match.gd",
	"router/route_location.gd",
	"router/http_request.gd",
	"router/http_response.gd",
	"router/route_context.gd",
	"router/app_router.gd",
	"adapters/workers_adapter.gd",
]


static func _emit_embedded_router(out_dir: String) -> Dictionary:
	var wfg_out_dir := out_dir.path_join("wfg")
	var emitted: Array = []
	for rel in EMBEDDED_ROUTER_FILES:
		var src_res := EMBEDDED_ROUTER_DIR.path_join(rel)
		if not FileAccess.file_exists(src_res):
			return {"ok": false, "error": "Embedded router file missing: %s" % src_res}
		var dst := wfg_out_dir.path_join(rel)
		var mk_err := WorkersPathUtil.ensure_dir(dst.get_base_dir())
		if mk_err != OK:
			return {"ok": false, "error": "Failed to create router dir %s (err=%d)" % [dst.get_base_dir(), mk_err]}
		var f := FileAccess.open(dst, FileAccess.WRITE)
		if f == null:
			return {"ok": false, "error": "Failed to write %s (err=%d)" % [dst, FileAccess.get_open_error()]}
		f.store_string(FileAccess.get_file_as_string(src_res))
		f.close()
		emitted.append({"resPath": "res://wfg/%s" % rel, "absPath": dst})
	return {"ok": true, "files": emitted}


static func _emit_embedded_runtime(out_dir: String) -> Dictionary:
	var runtime_out_dir := out_dir.path_join("runtime")
	var mk_err := WorkersPathUtil.ensure_dir(runtime_out_dir)
	if mk_err != OK:
		return {"ok": false, "error": "Failed to create runtime directory %s (err=%d)" % [runtime_out_dir, mk_err]}

	for fname in EMBEDDED_RUNTIME_FILES:
		var src_res := EMBEDDED_RUNTIME_DIR.path_join(fname)
		if not FileAccess.file_exists(src_res):
			return {"ok": false, "error": "Embedded runtime file missing: %s" % src_res}
		var content := FileAccess.get_file_as_string(src_res)
		var dst := runtime_out_dir.path_join(fname)
		var f := FileAccess.open(dst, FileAccess.WRITE)
		if f == null:
			return {"ok": false, "error": "Failed to write %s (err=%d)" % [dst, FileAccess.get_open_error()]}
		f.store_string(content)
		f.close()

	return {"ok": true, "importPath": "./runtime/index.js"}


static func _render_auth_expr(auth_cfg: Variant) -> Dictionary:
	if auth_cfg == null:
		return {"ok": true, "expr": "authPresets.none()"}
	if auth_cfg is String:
		if auth_cfg == "none":
			return {"ok": true, "expr": "authPresets.none()"}
		if auth_cfg == "jwt":
			return {"ok": true, "expr": "authPresets.jwt({})"}
		return {"ok": false, "error": "Unsupported auth preset in wfg.json: %s" % JSON.stringify(auth_cfg)}
	if auth_cfg is Dictionary:
		var preset := str(auth_cfg.get("preset", "none"))
		if preset == "none":
			return {"ok": true, "expr": "authPresets.none()"}
		if preset == "jwt":
			var opts: Dictionary = auth_cfg.duplicate(true)
			opts.erase("preset")
			return {"ok": true, "expr": "authPresets.jwt(%s)" % JSON.stringify(opts)}
		return {"ok": false, "error": "Unsupported auth preset in wfg.json: %s" % JSON.stringify(auth_cfg)}
	return {"ok": false, "error": "Unsupported auth preset in wfg.json: %s" % JSON.stringify(auth_cfg)}


static func generate_worker_entry(config_path: String, out_path_override: String = "", cwd: String = "", opts: Dictionary = {}) -> Dictionary:
	var base_cwd := cwd if not cwd.is_empty() else WorkersPathUtil.get_cwd()
	var abs_config_path := WorkersPathUtil.resolve_path(base_cwd, config_path)
	if not FileAccess.file_exists(abs_config_path):
		return {"ok": false, "error": "Config file not found: %s" % abs_config_path}

	var raw_text := FileAccess.get_file_as_string(abs_config_path)
	var parsed: Variant = JSON.parse_string(raw_text)
	if not (parsed is Dictionary):
		return {"ok": false, "error": "Invalid JSON in %s" % abs_config_path}
	var cfg: Dictionary = parsed

	var project_dir := abs_config_path.get_base_dir()
	var out_rel := out_path_override if not out_path_override.is_empty() else str(cfg.get("outFile", "build/index.js"))
	var out_file := WorkersPathUtil.resolve_path(project_dir, out_rel)
	var out_dir := out_file.get_base_dir()

	var runtime_cfg := str(cfg.get("runtime", "")).strip_edges()
	var runtime_import := ""
	var emitted_runtime := false
	if runtime_cfg.is_empty() or runtime_cfg == "embedded":
		var emit_res := _emit_embedded_runtime(out_dir)
		if not bool(emit_res.get("ok", false)):
			return emit_res
		runtime_import = str(emit_res["importPath"])
		emitted_runtime = true
	else:
		var runtime_path := WorkersPathUtil.resolve_path(project_dir, runtime_cfg)
		runtime_import = WorkersPathUtil.to_posix_import(out_dir, runtime_path)

	var wasm_path := WorkersPathUtil.resolve_path(project_dir, str(cfg.get("wasm", "../worker-demo/src/godot_workers.wasm")))
	var glue_path := WorkersPathUtil.resolve_path(project_dir, str(cfg.get("wasmGlue", "../worker-demo/src/godot_workers.js")))

	var imports: PackedStringArray = [
		"import { defineGodotWorker, authPresets } from %s;" % JSON.stringify(runtime_import),
		"import wasmModule from %s;" % JSON.stringify(WorkersPathUtil.to_posix_import(out_dir, wasm_path)),
		"import createGodotWorkers from %s;" % JSON.stringify(WorkersPathUtil.to_posix_import(out_dir, glue_path)),
	]

	var import_by_abs: Dictionary = {}

	var register_script := func(rel_path: String) -> String:
		var abs_path := WorkersPathUtil.resolve_path(project_dir, rel_path)
		if import_by_abs.has(abs_path):
			return str(import_by_abs[abs_path])
		var var_name := "_gdScript%d" % import_by_abs.size()
		import_by_abs[abs_path] = var_name
		imports.append("import %s from %s;" % [var_name, JSON.stringify(WorkersPathUtil.to_posix_import(out_dir, abs_path))])
		return var_name

	var http_script_expr := "null"
	if cfg.has("httpScript") and cfg["httpScript"] != null and not str(cfg["httpScript"]).is_empty():
		http_script_expr = register_script.call(str(cfg["httpScript"]))

	var top_script_lines: PackedStringArray = []
	var top_scripts_map: Variant = cfg.get("scripts", null)
	var explicit_res_paths: Dictionary = {}
	if top_scripts_map is Dictionary:
		for res_path_key in top_scripts_map.keys():
			explicit_res_paths[str(res_path_key)] = true

	if bool(cfg.get("httpRouter", false)):
		var router_emit := _emit_embedded_router(out_dir)
		if not bool(router_emit.get("ok", false)):
			return router_emit
		for item in router_emit["files"]:
			var rpath := str(item["resPath"])
			if explicit_res_paths.has(rpath):
				continue
			var abs_p := str(item["absPath"])
			var var_name := "_gdScript%d" % import_by_abs.size()
			import_by_abs[abs_p] = var_name
			imports.append("import %s from %s;" % [var_name, JSON.stringify(WorkersPathUtil.to_posix_import(out_dir, abs_p))])
			top_script_lines.append("\t\t%s: %s," % [JSON.stringify(rpath), var_name])

	if top_scripts_map is Dictionary:
		for res_path_key in top_scripts_map.keys():
			var res_path := str(res_path_key)
			var rel_file := str(top_scripts_map[res_path_key])
			var var_name: String = register_script.call(rel_file)
			top_script_lines.append("\t\t%s: %s," % [JSON.stringify(res_path), var_name])

	var host_calls_expr := ""
	if cfg.has("hostCalls") and cfg["hostCalls"] != null and not str(cfg["hostCalls"]).strip_edges().is_empty():
		var hc_path := WorkersPathUtil.resolve_path(project_dir, str(cfg["hostCalls"]))
		imports.append("import _customHostCalls from %s;" % JSON.stringify(WorkersPathUtil.to_posix_import(out_dir, hc_path)))
		host_calls_expr = "_customHostCalls"

	var sync_host_calls_expr := ""
	if cfg.has("syncHostCalls") and cfg["syncHostCalls"] != null and not str(cfg["syncHostCalls"]).strip_edges().is_empty():
		var shc_path := WorkersPathUtil.resolve_path(project_dir, str(cfg["syncHostCalls"]))
		imports.append("import _customSyncHostCalls from %s;" % JSON.stringify(WorkersPathUtil.to_posix_import(out_dir, shc_path)))
		sync_host_calls_expr = "_customSyncHostCalls"

	var top_auth := _render_auth_expr(cfg.get("auth", null))
	if not bool(top_auth.get("ok", false)):
		return top_auth

	var do_entries: PackedStringArray = []
	var do_class_names: PackedStringArray = []
	var do_map: Variant = cfg.get("durableObjects", {})
	if do_map is Dictionary:
		for class_name_key in do_map.keys():
			var cls_name := str(class_name_key)
			var spec: Dictionary = do_map[class_name_key]
			do_class_names.append(cls_name)

			var script_lines: PackedStringArray = []
			var scripts_map: Variant = spec.get("scripts", {})
			if scripts_map is Dictionary:
				for res_path_key in scripts_map.keys():
					var res_path := str(res_path_key)
					var rel_file := str(scripts_map[res_path_key])
					var var_name: String = register_script.call(rel_file)
					script_lines.append("\t\t\t\t%s: %s," % [JSON.stringify(res_path), var_name])

			var prefix_expr := "null"
			if spec.has("prefix") and spec["prefix"] != null:
				prefix_expr = JSON.stringify(str(spec["prefix"]))

			var tick_val: Variant = spec.get("tickMs", 0)
			var tick_str := str(int(tick_val)) if typeof(tick_val) == TYPE_INT or float(tick_val) == floor(float(tick_val)) else str(tick_val)

			var fields: PackedStringArray = [
				"\t\t\tbinding: %s," % JSON.stringify(str(spec.get("binding", cls_name.to_upper()))),
				"\t\t\tprefix: %s," % prefix_expr,
				"\t\t\tdefaultName: %s," % JSON.stringify(str(spec.get("defaultName", "default"))),
				"\t\t\tmainScript: %s," % JSON.stringify(str(spec.get("mainScript", "res://server.gd"))),
				"\t\t\ttickMs: %s," % tick_str,
				"\t\t\tscripts: {\n%s\n\t\t\t}," % "\n".join(script_lines),
			]
			if spec.has("initMethod") and spec["initMethod"] != null and not str(spec["initMethod"]).is_empty():
				fields.append("\t\t\tinitMethod: %s," % JSON.stringify(str(spec["initMethod"])))
			if spec.has("httpMethod") and spec["httpMethod"] != null and not str(spec["httpMethod"]).is_empty():
				fields.append("\t\t\thttpMethod: %s," % JSON.stringify(str(spec["httpMethod"])))
			if spec.has("auth") and spec["auth"] != null:
				var do_auth := _render_auth_expr(spec["auth"])
				if not bool(do_auth.get("ok", false)):
					return do_auth
				fields.append("\t\t\tauth: %s," % str(do_auth["expr"]))

			do_entries.append("\t\t%s: {\n%s\n\t\t}," % [cls_name, "\n".join(fields)])

	var script_files: PackedStringArray = []
	for abs_script_path in import_by_abs.keys():
		script_files.append(str(abs_script_path))

	var lint_cfg := WorkersLintCmd.resolve_rule_config(cfg.get("lint", null))
	if bool(opts.get("noLint", false)):
		lint_cfg["enabled"] = false
	if bool(opts.get("lintStrict", false)):
		lint_cfg["strict"] = true

	var lint_res := WorkersLintCmd.lint_files(script_files, lint_cfg, true)
	if not bool(lint_res.get("ok", true)):
		return {
			"ok": false,
			"error": "Lint failed with %d error(s)" % int(lint_res.get("errorCount", 0)),
			"lint": lint_res,
		}

	var lines: PackedStringArray = []
	lines.append("// AUTO-GENERATED by wfg build — do not edit directly.")
	for imp in imports:
		lines.append(imp)
	lines.append("")
	lines.append("const { durableObjects, worker, ready } = defineGodotWorker({")
	lines.append("\twasmModule,")
	lines.append("\tcreateGodotWorkers,")
	lines.append("\thttpScript: %s," % http_script_expr)
	if cfg.has("httpRouter") and cfg["httpRouter"] != null:
		lines.append("\thttpRouter: %s," % ("true" if bool(cfg["httpRouter"]) else "false"))
	if not top_script_lines.is_empty():
		lines.append("\tscripts: {\n%s\n\t}," % "\n".join(top_script_lines))
	lines.append("\tauth: %s," % str(top_auth["expr"]))
	if cfg.has("isolation") and cfg["isolation"] != null and not str(cfg["isolation"]).is_empty():
		lines.append("\tisolation: %s," % JSON.stringify(str(cfg["isolation"])))
	if cfg.has("prewarm") and cfg["prewarm"] != null:
		lines.append("\tprewarm: %s," % ("true" if bool(cfg["prewarm"]) else "false"))
	if not host_calls_expr.is_empty():
		lines.append("\thostCalls: %s," % host_calls_expr)
	if not sync_host_calls_expr.is_empty():
		lines.append("\tsyncHostCalls: %s," % sync_host_calls_expr)
	if cfg.has("spaFallback") and cfg["spaFallback"] != null:
		lines.append("\tspaFallback: %s," % JSON.stringify(cfg["spaFallback"]))
	lines.append("\tdurableObjects: {")
	for entry in do_entries:
		lines.append(entry)
	lines.append("\t},")
	lines.append("});")
	lines.append("await ready;")
	lines.append("")
	if not do_class_names.is_empty():
		lines.append("export const { %s } = durableObjects;" % ", ".join(do_class_names))
	lines.append("export default worker;")
	lines.append("")

	var code := "\n".join(lines)
	var mk_err := WorkersPathUtil.ensure_dir(out_dir)
	if mk_err != OK:
		return {"ok": false, "error": "Failed to create output directory %s (err=%d)" % [out_dir, mk_err]}

	var f := FileAccess.open(out_file, FileAccess.WRITE)
	if f == null:
		return {"ok": false, "error": "Failed to write %s (err=%d)" % [out_file, FileAccess.get_open_error()]}
	f.store_string(code)
	f.close()

	return {
		"ok": true,
		"outFile": out_file,
		"doClassNames": do_class_names,
		"emittedRuntime": emitted_runtime,
		"code": code,
		"lint": lint_res,
	}
