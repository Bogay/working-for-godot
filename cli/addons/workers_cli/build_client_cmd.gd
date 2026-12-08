class_name WorkersBuildClientCmd
extends RefCounted

const DEFAULT_LOADER_TEMPLATE := "res://addons/workers_cli/templates/web_loader.html"
const FETCH_TEMPLATE_SCRIPT := "res://addons/workers_cli/scripts/fetch_web_template.py"
const DEFAULT_CHUNK_BYTES := 16 * 1024 * 1024 # 16 MiB chunks (under 25 MiB Cloudflare asset cap)
const CF_ASSET_LIMIT_BYTES := 25 * 1024 * 1024


static func _default_template_dir(godot_bin: String) -> String:
	var ver := Engine.get_version_info()
	var ver_folder := "%d.%d.%d.%s" % [int(ver.get("major", 4)), int(ver.get("minor", 7)), int(ver.get("patch", 2)), str(ver.get("status", "stable"))]
	var bin_dir := godot_bin.get_base_dir()
	if FileAccess.file_exists(bin_dir.path_join("._sc_")) or FileAccess.file_exists(bin_dir.path_join("_sc_")):
		return bin_dir.path_join("editor_data/export_templates").path_join(ver_folder)
	return OS.get_data_dir().path_join("godot/export_templates").path_join(ver_folder)


static func ensure_web_template(godot_bin: String, target_dir_override: String = "") -> Dictionary:
	var target_dir := target_dir_override if not target_dir_override.is_empty() else _default_template_dir(godot_bin)
	var tpl_zip := target_dir.path_join("web_nothreads_release.zip")
	if FileAccess.file_exists(tpl_zip):
		return {"ok": true, "cached": true, "targetDir": target_dir}

	var script_abs := ProjectSettings.globalize_path(FETCH_TEMPLATE_SCRIPT)
	var ver := Engine.get_version_info()
	var tag := "%d.%d.%d-%s" % [int(ver.get("major", 4)), int(ver.get("minor", 7)), int(ver.get("patch", 2)), str(ver.get("status", "stable"))]
	var out: Array = []
	var rc := OS.execute("python3", PackedStringArray([script_abs, "--version", tag, "--target-dir", target_dir]), out, true)
	if rc != 0:
		return {"ok": false, "error": "Failed to fetch web template (exit=%d):\n%s" % [rc, "\n".join(out)]}
	return {"ok": true, "cached": false, "targetDir": target_dir}


static func _sha256_hex(bytes: PackedByteArray) -> String:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(bytes)
	return ctx.finish().hex_encode()


static func _extract_godot_config(exported_html: String) -> String:
	var marker_idx := exported_html.find("const GODOT_CONFIG")
	if marker_idx == -1:
		return ""
	var eq_idx := exported_html.find("=", marker_idx)
	if eq_idx == -1:
		return ""
	var start_idx := exported_html.find("{", eq_idx)
	if start_idx == -1:
		return ""
	var depth := 0
	var in_str := false
	var escaped := false
	for i in range(start_idx, exported_html.length()):
		var ch := exported_html.substr(i, 1)
		if in_str:
			if escaped:
				escaped = false
			elif ch == "\\":
				escaped = true
			elif ch == "\"":
				in_str = false
			continue
		if ch == "\"":
			in_str = true
		elif ch == "{":
			depth += 1
		elif ch == "}":
			depth -= 1
			if depth == 0:
				return exported_html.substr(start_idx, i - start_idx + 1)
	return ""


static func _collect_files_recursive(dir_path: String) -> PackedStringArray:
	var out: PackedStringArray = []
	var da := DirAccess.open(dir_path)
	if da == null:
		return out
	da.list_dir_begin()
	var entry := da.get_next()
	while not entry.is_empty():
		if entry != "." and entry != "..":
			var full := dir_path.path_join(entry)
			if da.current_is_dir():
				for sub in _collect_files_recursive(full):
					out.append(sub)
			else:
				out.append(full)
		entry = da.get_next()
	da.list_dir_end()
	out.sort()
	return out


## Splits `index.wasm` in `out_dir` into chunks, injects `GODOT_CONFIG` into
## `web_loader.html`, and validates every asset against Cloudflare's 25 MiB cap.
static func chunk_and_package(out_dir: String, opts: Dictionary = {}) -> Dictionary:
	var chunk_bytes := int(opts.get("chunkBytes", DEFAULT_CHUNK_BYTES))
	if chunk_bytes <= 0:
		chunk_bytes = DEFAULT_CHUNK_BYTES
	var asset_limit := int(opts.get("assetLimitBytes", CF_ASSET_LIMIT_BYTES))
	var app_title := str(opts.get("title", "Working for Godot — Web Client"))
	var loader_path := str(opts.get("loader", ""))

	var export_html := out_dir.path_join("index.html")
	if not FileAccess.file_exists(export_html):
		return {"ok": false, "error": "Expected exported HTML at %s" % export_html}

	var generated_html := FileAccess.get_file_as_string(export_html)
	var config_json := _extract_godot_config(generated_html)
	if config_json.is_empty():
		return {"ok": false, "error": "Could not extract GODOT_CONFIG from %s" % export_html}

	var wasm_path := out_dir.path_join("index.wasm")
	if not FileAccess.file_exists(wasm_path):
		return {"ok": false, "error": "Expected exported WASM at %s" % wasm_path}

	var wasm_bytes := FileAccess.get_file_as_bytes(wasm_path)
	var total_size := wasm_bytes.size()
	var sha256 := _sha256_hex(wasm_bytes)

	var part_names: Array = []
	var offset := 0
	var idx := 0
	while offset < total_size or (total_size == 0 and idx == 0):
		var end_idx := mini(offset + chunk_bytes, total_size)
		var slice := wasm_bytes.slice(offset, end_idx)
		var part_name := "index.wasm.part%02d" % idx
		var part_path := out_dir.path_join(part_name)
		var pf := FileAccess.open(part_path, FileAccess.WRITE)
		if pf == null:
			return {"ok": false, "error": "Failed to write %s (err=%d)" % [part_path, FileAccess.get_open_error()]}
		pf.store_buffer(slice)
		pf.close()
		part_names.append(part_name)
		offset = end_idx
		idx += 1
		if total_size == 0:
			break

	DirAccess.remove_absolute(wasm_path)

	var template_path := loader_path if not loader_path.is_empty() else DEFAULT_LOADER_TEMPLATE
	if not FileAccess.file_exists(template_path):
		return {"ok": false, "error": "Web loader template not found: %s" % template_path}

	var loader_html := FileAccess.get_file_as_string(template_path)
	var final_html := (
		loader_html
		.replace("$APP_TITLE", app_title)
		.replace("$GODOT_CONFIG", config_json)
		.replace("$WASM_TARGET_FILE", JSON.stringify("index.wasm"))
		.replace("$WASM_PARTS_JSON", JSON.stringify(part_names))
		.replace("$WASM_TOTAL_SIZE", str(total_size))
	)

	var hf := FileAccess.open(export_html, FileAccess.WRITE)
	if hf == null:
		return {"ok": false, "error": "Failed to write %s (err=%d)" % [export_html, FileAccess.get_open_error()]}
	hf.store_string(final_html)
	hf.close()

	var files: Array = []
	for file_path in _collect_files_recursive(out_dir):
		var f := FileAccess.open(file_path, FileAccess.READ)
		var sz := f.get_length() if f != null else 0
		if f != null:
			f.close()
		files.append({"path": file_path, "size": sz})
		if asset_limit > 0 and sz > asset_limit:
			return {
				"ok": false,
				"error": "Asset %s (%d bytes) exceeds %d byte Cloudflare Static Asset limit" % [file_path, sz, asset_limit],
			}

	return {
		"ok": true,
		"outDir": out_dir,
		"sha256": sha256,
		"totalWasmBytes": total_size,
		"parts": part_names,
		"files": files,
	}


## Exports a Godot Web client and packages its WASM chunks for Cloudflare Static Assets.
static func build_web_client(opts: Dictionary, cwd: String = "") -> Dictionary:
	var base_cwd := cwd if not cwd.is_empty() else WorkersPathUtil.get_cwd()
	var project_dir := WorkersPathUtil.resolve_path(base_cwd, str(opts.get("project", "client")))
	var out_dir := WorkersPathUtil.resolve_path(base_cwd, str(opts.get("out", "public")))
	var preset := str(opts.get("preset", "Web"))
	var godot_bin := str(opts.get("godot", ""))
	if godot_bin.is_empty():
		godot_bin = OS.get_executable_path()

	if not FileAccess.file_exists(project_dir.path_join("project.godot")):
		return {"ok": false, "error": "Godot project not found at %s" % project_dir}

	if bool(opts.get("fetchTemplate", false)):
		var tpl_res := ensure_web_template(godot_bin, str(opts.get("templateDir", "")))
		if not bool(tpl_res.get("ok", false)):
			return tpl_res

	WorkersPathUtil.remove_dir_recursive(out_dir)
	var mk_err := WorkersPathUtil.ensure_dir(out_dir)
	if mk_err != OK:
		return {"ok": false, "error": "Failed to create output directory %s (err=%d)" % [out_dir, mk_err]}

	var export_html := out_dir.path_join("index.html")
	var exec_args := PackedStringArray([
		"--headless",
		"--path", project_dir,
		"--export-release", preset, export_html,
	])
	var exec_output: Array = []
	var exit_code := OS.execute(godot_bin, exec_args, exec_output, true)
	if exit_code != 0:
		return {
			"ok": false,
			"error": "Godot web export failed (exit=%d):\n%s" % [exit_code, "\n".join(exec_output)],
		}

	var pkg_opts := opts.duplicate(true)
	if not str(opts.get("loader", "")).is_empty():
		pkg_opts["loader"] = WorkersPathUtil.resolve_path(base_cwd, str(opts["loader"]))
	return chunk_and_package(out_dir, pkg_opts)
