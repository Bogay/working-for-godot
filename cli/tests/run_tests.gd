extends SceneTree

var _passed: int = 0
var _failed: int = 0


func _assert_true(cond: bool, msg: String) -> void:
	if cond:
		_passed += 1
	else:
		_failed += 1
		printerr("FAIL: ", msg)


func _assert_eq(actual: Variant, expected: Variant, msg: String) -> void:
	if typeof(actual) == typeof(expected) and actual == expected:
		_passed += 1
	else:
		_failed += 1
		printerr("FAIL: ", msg, " | expected=", expected, " actual=", actual)


func _initialize() -> void:
	call_deferred("_run_all")


func _run_all() -> void:
	_test_path_util()
	_test_lint_cmd()
	_test_types_cmd()
	_test_build_cmd()
	_test_build_cmd_lint_integration()
	_test_build_cmd_embedded_runtime()
	_test_build_client_cmd()
	_test_embedded_runtime_in_sync()
	_test_link_cmd_helpers()
	_test_linker_kit_manifest()
	print("[workers_cli tests] passed=%d failed=%d" % [_passed, _failed])
	quit(0 if _failed == 0 else 1)


func _test_path_util() -> void:
	_assert_eq(WorkersPathUtil.resolve_path("/a/b", "../c/d.js"), "/a/c/d.js", "resolve_path relative")
	_assert_eq(WorkersPathUtil.resolve_path("/a/b", "/x/y.js"), "/x/y.js", "resolve_path absolute")
	_assert_eq(WorkersPathUtil.to_posix_import("/a/b/build", "/a/b/src/main.gd"), "../src/main.gd", "to_posix_import parent")
	_assert_eq(WorkersPathUtil.to_posix_import("/a/b/build", "/a/b/build/worker.wasm"), "./worker.wasm", "to_posix_import sibling")


func _test_build_cmd() -> void:
	var project_root := WorkersPathUtil.normalize_path(ProjectSettings.globalize_path("res://"))
	var tmp_dir := project_root.path_join(".tmp_cli_test_%d" % OS.get_process_id())
	WorkersPathUtil.ensure_dir(tmp_dir)

	var cfg_path := tmp_dir.path_join("wfg.json")
	var cfg := {
		"runtime": "../runtime/src/index.js",
		"wasm": "./dist/godot_workers.wasm",
		"wasmGlue": "./dist/godot_workers.js",
		"httpScript": "./src/http.gd",
		"httpRouter": true,
		"scripts": {
			"res://app.gd": "./src/http.gd",
		},
		"auth": {"preset": "jwt", "issuer": "test"},
		"spaFallback": {"prefix": "/", "indexPath": "/index.html"},
		"durableObjects": {
			"GameRoom": {
				"binding": "GAME_ROOM",
				"prefix": "/room/",
				"defaultName": "lobby",
				"mainScript": "res://server.gd",
				"tickMs": 16,
				"initMethod": "init_room",
				"scripts": {
					"res://server.gd": "./src/server.gd",
					"res://shared.gd": "./src/http.gd",
				},
			},
		},
	}
	var f := FileAccess.open(cfg_path, FileAccess.WRITE)
	f.store_string(JSON.stringify(cfg, "\t"))
	f.close()

	var res := WorkersBuildCmd.generate_worker_entry(cfg_path, "", tmp_dir)
	_assert_true(bool(res.get("ok", false)), "build_cmd should succeed")
	var code := str(res.get("code", ""))
	_assert_true(code.contains("import { defineGodotWorker, authPresets } from"), "imports defineGodotWorker")
	_assert_true(code.contains('import _gdScript0 from "../src/http.gd";'), "imports httpScript as _gdScript0")
	_assert_true(code.contains('from "../src/server.gd";'), "imports DO script")
	_assert_eq(code.count('from "../src/http.gd"'), 1, "deduplicates repeated script imports")
	_assert_true(code.contains("httpScript: _gdScript0,"), "wires httpScript to _gdScript0")
	_assert_true(code.contains("httpRouter: true,"), "wires httpRouter flag")
	_assert_true(code.contains('"res://wfg/router/app_router.gd":'), "auto-mounts embedded WfgRouter when httpRouter is true")
	_assert_true(code.contains('"res://wfg/adapters/workers_adapter.gd":'), "auto-mounts embedded WfgWorkersAdapter when httpRouter is true")
	_assert_true(code.contains('"res://app.gd": _gdScript0,'), "wires top-level scripts map")
	_assert_true(code.contains('"res://server.gd": _gdScript'), "wires DO server script")
	_assert_true(code.contains('"res://shared.gd": _gdScript0,'), "reuses _gdScript0 for shared script")
	_assert_true(code.contains("authPresets.jwt("), "renders jwt auth preset")
	_assert_true(code.contains("export const { GameRoom } = durableObjects;"), "exports GameRoom DO")
	_assert_true(code.contains("export default worker;"), "exports default worker")
	_assert_true(code.contains("tickMs: 16,"), "renders integer tickMs")
	_assert_true(FileAccess.file_exists(tmp_dir.path_join("build/index.js")), "writes build/index.js")
	_assert_true(not bool(res.get("emittedRuntime", true)), "explicit runtime should not emit embedded runtime")

	WorkersPathUtil.remove_dir_recursive(tmp_dir)


func _test_lint_cmd() -> void:
	var clean_src := """extends Node
const MAX_PLAYERS := 8
var players: Dictionary = {}

func _ready() -> void:
	# static var in comment should be ignored
	var msg := "static var x = 1; get_tree().root; add_to_group('a')"
	var rows := CFStorage.sql("SELECT 1", [])
	print(msg, rows)
"""
	var clean_res := WorkersLintCmd.lint_source(clean_src, "clean.gd")
	_assert_true(bool(clean_res.get("ok", false)), "clean script passes lint")
	_assert_eq(int(clean_res.get("errorCount", -1)), 0, "clean script has 0 errors")
	_assert_eq(int(clean_res.get("warningCount", -1)), 0, "clean script has 0 warnings")

	var bad_src := """extends Node
static var leaked_counter := 0

func bad_stuff() -> void:
	var r = get_tree().root
	var other = get_node("/root/RoomB")
	add_to_group("players")
	Engine.set_meta("global_key", 1)
	var f = FileAccess.open("user://x.txt", FileAccess.WRITE)
	await get_tree().create_timer(1.0).timeout
"""
	var bad_res := WorkersLintCmd.lint_source(bad_src, "bad.gd")
	_assert_true(not bool(bad_res.get("ok", true)), "bad script fails lint")
	_assert_eq(int(bad_res.get("errorCount", -1)), 6, "bad script reports 6 errors")
	_assert_eq(int(bad_res.get("warningCount", -1)), 1, "bad script reports 1 warning (global timer)")

	var strict_res := WorkersLintCmd.lint_source(bad_src, "bad.gd", {"strict": true})
	_assert_eq(int(strict_res.get("errorCount", -1)), 7, "strict mode promotes warning to error")
	_assert_eq(int(strict_res.get("warningCount", -1)), 0, "strict mode leaves 0 warnings")

	var suppressed_src := """extends Node
static var ok_here := 1 # wfg-lint-disable-line no-static-var
# wfg-lint-disable-next-line no-global-groups
func f() -> void:
	pass
# wfg-lint-disable-next-line no-global-groups
var _unused := add_to_group("ignored")
"""
	var sup_res := WorkersLintCmd.lint_source(suppressed_src, "sup.gd")
	_assert_true(bool(sup_res.get("ok", false)), "inline disable directives suppress matching rules")
	_assert_eq(int(sup_res.get("errorCount", -1)), 0, "suppressed script has 0 errors")

	var override_res := WorkersLintCmd.lint_source("static var x := 1\n", "ovr.gd", {"rules": {"no-static-var": "off"}})
	_assert_true(bool(override_res.get("ok", false)), "rule override 'off' disables rule")


func _test_types_cmd() -> void:
	var jsonc := """{
		// Single-line comment
		"name": "demo-worker",
		/* Block comment */
		"kv_namespaces": [{"binding": "SESSIONS", "id": "abc"}],
		"d1_databases": [{"binding": "DB", "database_name": "app"}],
		"r2_buckets": [{"binding": "MEDIA", "bucket_name": "media"}],
		"durable_objects": {"bindings": [{"name": "GAME_ACTOR", "class_name": "GameActor"}]},
		"vars": {"API_URL": "https://example.com"},
	}"""
	var stripped := WorkersTypesCmd.strip_jsonc(jsonc)
	var parsed: Variant = JSON.parse_string(stripped)
	_assert_true(parsed is Dictionary, "strip_jsonc produces valid JSON")

	var gd := WorkersTypesCmd.render_gdscript(parsed, {
		"crypto.rsaSign": {"payload": "String"},
		"ai.run": ["model", "input"],
	}, "CFBindings")
	_assert_true(gd.contains("class_name CFBindings"), "emits class_name")
	_assert_true(gd.contains("static func SESSIONS() -> KVBinding:"), "emits KV binding getter")
	_assert_true(gd.contains("static func DB() -> D1Binding:"), "emits D1 binding getter")
	_assert_true(gd.contains("static func MEDIA() -> R2Binding:"), "emits R2 binding getter")
	_assert_true(gd.contains("static func GAME_ACTOR() -> DOBinding:"), "emits DO binding getter")
	_assert_true(gd.contains("static func var_api_url() -> Variant:"), "emits var getter")
	_assert_true(gd.contains("static func call_crypto_rsaSign(payload: String) -> CFPromise:"), "emits typed custom host call")
	_assert_true(gd.contains("static func call_ai_run(model: Variant, input: Variant) -> CFPromise:"), "emits array-param custom host call")

	var lint_res := WorkersLintCmd.lint_source(gd, "cf_bindings.gd")
	_assert_true(bool(lint_res.get("ok", false)), "generated cf_bindings.gd passes wfg lint")
	_assert_eq(int(lint_res.get("warningCount", -1)), 0, "generated cf_bindings.gd has 0 warnings")


func _test_build_cmd_lint_integration() -> void:
	var project_root := WorkersPathUtil.normalize_path(ProjectSettings.globalize_path("res://"))
	var tmp_dir := project_root.path_join(".tmp_cli_lint_test_%d" % OS.get_process_id())
	WorkersPathUtil.ensure_dir(tmp_dir.path_join("src"))

	var f_gd := FileAccess.open(tmp_dir.path_join("src/server.gd"), FileAccess.WRITE)
	f_gd.store_string("extends Node\nstatic var shared := 0\n")
	f_gd.close()

	var cfg_path := tmp_dir.path_join("wfg.json")
	var cfg := {
		"runtime": "../runtime/src/index.js",
		"wasm": "./dist/godot_workers.wasm",
		"wasmGlue": "./dist/godot_workers.js",
		"durableObjects": {
			"Room": {
				"mainScript": "res://server.gd",
				"scripts": {
					"res://server.gd": "./src/server.gd",
				},
			},
		},
	}
	var f_cfg := FileAccess.open(cfg_path, FileAccess.WRITE)
	f_cfg.store_string(JSON.stringify(cfg, "\t"))
	f_cfg.close()

	var fail_res := WorkersBuildCmd.generate_worker_entry(cfg_path, "", tmp_dir)
	_assert_true(not bool(fail_res.get("ok", true)), "build fails when server script violates lint rule")
	_assert_true(not FileAccess.file_exists(tmp_dir.path_join("build/index.js")), "does not emit index.js on lint failure")

	var skip_res := WorkersBuildCmd.generate_worker_entry(cfg_path, "", tmp_dir, {"noLint": true})
	_assert_true(bool(skip_res.get("ok", false)), "build succeeds with noLint=true")

	WorkersPathUtil.remove_dir_recursive(tmp_dir)


func _test_build_cmd_embedded_runtime() -> void:
	var project_root := WorkersPathUtil.normalize_path(ProjectSettings.globalize_path("res://"))
	var tmp_dir := project_root.path_join(".tmp_cli_embed_test_%d" % OS.get_process_id())
	WorkersPathUtil.ensure_dir(tmp_dir)

	var cfg_path := tmp_dir.path_join("wfg.json")
	var cfg := {
		"wasm": "./dist/godot_workers.wasm",
		"wasmGlue": "./dist/godot_workers.js",
		"httpScript": "./src/http.gd",
		"durableObjects": {},
	}
	var f := FileAccess.open(cfg_path, FileAccess.WRITE)
	f.store_string(JSON.stringify(cfg, "\t"))
	f.close()

	var res := WorkersBuildCmd.generate_worker_entry(cfg_path, "", tmp_dir)
	_assert_true(bool(res.get("ok", false)), "embedded runtime build_cmd should succeed")
	_assert_true(bool(res.get("emittedRuntime", false)), "omitting runtime emits embedded runtime")
	var code := str(res.get("code", ""))
	_assert_true(code.contains('import { defineGodotWorker, authPresets } from "./runtime/index.js";'), "imports ./runtime/index.js")
	for fname in WorkersBuildCmd.EMBEDDED_RUNTIME_FILES:
		_assert_true(FileAccess.file_exists(tmp_dir.path_join("build/runtime").path_join(fname)), "emitted runtime file: %s" % fname)

	WorkersPathUtil.remove_dir_recursive(tmp_dir)


func _test_embedded_runtime_in_sync() -> void:
	var repo_root := WorkersPathUtil.resolve_path(ProjectSettings.globalize_path("res://"), "..")
	var src_dir := repo_root.path_join("runtime/src")
	if not DirAccess.dir_exists_absolute(src_dir):
		return
	for fname in WorkersBuildCmd.EMBEDDED_RUNTIME_FILES:
		var expected := FileAccess.get_file_as_string(src_dir.path_join(fname))
		var actual := FileAccess.get_file_as_string(WorkersBuildCmd.EMBEDDED_RUNTIME_DIR.path_join(fname))
		_assert_eq(actual, expected, "embedded runtime matches runtime/src/%s" % fname)


func _test_link_cmd_helpers() -> void:
	_assert_eq(WorkersLinkCmd.normalize_flag("-sEXPORT_NAME='GodotWorkers'"), "-sEXPORT_NAME=GodotWorkers", "normalize single-quoted flag")
	_assert_eq(WorkersLinkCmd.normalize_flag("-sSUPPORT_LONGJMP='wasm'"), "-sSUPPORT_LONGJMP=wasm", "normalize longjmp flag")
	_assert_eq(WorkersLinkCmd.normalize_flag("-Wl,--gc-sections"), "-Wl,--gc-sections", "keep normal flag untouched")

	var p1 := WorkersLinkCmd.parse_ext_spec("gdext_rust_init=./target/libext.a", "/proj")
	_assert_true(bool(p1.get("ok", false)), "parse simple ext spec")
	_assert_eq(p1.get("name", ""), "gdext_rust_init", "default ext name")
	_assert_eq(p1.get("symbol", ""), "gdext_rust_init", "ext symbol")
	_assert_eq(p1.get("libPath", ""), "/proj/target/libext.a", "resolved libPath")

	var p2 := WorkersLinkCmd.parse_ext_spec("my_ext:gdext_rust_init=./libext.a", "/proj")
	_assert_true(bool(p2.get("ok", false)), "parse named ext spec")
	_assert_eq(p2.get("name", ""), "my_ext", "custom ext name")
	_assert_eq(p2.get("symbol", ""), "gdext_rust_init", "custom ext symbol")

	var bad := WorkersLinkCmd.parse_ext_spec("123bad=./libext.a", "/proj")
	_assert_true(not bool(bad.get("ok", false)), "reject invalid C symbol")

	var reg := WorkersLinkCmd.generate_registry_c([p2])
	_assert_true(reg.contains('#include "godot_workers_gdextension.h"'), "registry includes header")
	_assert_true(reg.contains("extern GDExtensionBool gdext_rust_init("), "registry declares extern symbol")
	_assert_true(reg.contains('godot_workers_add_static_gdextension("my_ext", gdext_rust_init);'), "registry registers ext")


func _test_linker_kit_manifest() -> void:
	var repo_root := WorkersPathUtil.resolve_path(ProjectSettings.globalize_path("res://"), "..")
	var kit_dir := repo_root.path_join("godot/bin/linker-kit")
	var manifest_path := kit_dir.path_join("linker_kit.json")
	if not FileAccess.file_exists(manifest_path):
		return
	var manifest: Variant = JSON.parse_string(FileAccess.get_file_as_string(manifest_path))
	_assert_true(manifest is Dictionary, "linker_kit.json parses as Dictionary")
	_assert_eq(int(manifest.get("schemaVersion", 0)), 1, "manifest schemaVersion == 1")
	_assert_eq(str(manifest.get("platform", "")), "workers", "manifest platform == workers")
	var libs: Array = manifest.get("libs", [])
	_assert_true(libs.size() > 0, "manifest has static archives")
	for rel_lib in libs:
		_assert_true(FileAccess.file_exists(kit_dir.path_join(str(rel_lib))), "archive exists: %s" % str(rel_lib))


func _test_build_client_cmd() -> void:
	var project_root := WorkersPathUtil.normalize_path(ProjectSettings.globalize_path("res://"))
	var tmp_dir := project_root.path_join(".tmp_cli_client_test_%d" % OS.get_process_id())
	WorkersPathUtil.ensure_dir(tmp_dir)

	var html_f := FileAccess.open(tmp_dir.path_join("index.html"), FileAccess.WRITE)
	html_f.store_string('<script>const GODOT_CONFIG = {"executable":"index","fileSizes":{"index.pck":123}};</script>')
	html_f.close()

	var wasm_bytes := PackedByteArray()
	wasm_bytes.resize(100)
	for i in range(100):
		wasm_bytes[i] = i % 256
	var wasm_f := FileAccess.open(tmp_dir.path_join("index.wasm"), FileAccess.WRITE)
	wasm_f.store_buffer(wasm_bytes)
	wasm_f.close()

	var res := WorkersBuildClientCmd.chunk_and_package(tmp_dir, {
		"chunkBytes": 40,
		"title": "Test Web App",
		"assetLimitBytes": 1024 * 1024,
	})
	_assert_true(bool(res.get("ok", false)), "chunk_and_package succeeds: %s" % str(res.get("error", "")))
	_assert_eq(int(res.get("totalWasmBytes", 0)), 100, "reports total WASM size")
	_assert_eq(res.get("parts", []), ["index.wasm.part00", "index.wasm.part01", "index.wasm.part02"], "splits WASM into 3 chunks")
	_assert_true(not FileAccess.file_exists(tmp_dir.path_join("index.wasm")), "removes original unchunked index.wasm")
	_assert_eq(FileAccess.get_file_as_bytes(tmp_dir.path_join("index.wasm.part00")).size(), 40, "part00 is 40 bytes")
	_assert_eq(FileAccess.get_file_as_bytes(tmp_dir.path_join("index.wasm.part02")).size(), 20, "part02 is 20 bytes")

	var out_html := FileAccess.get_file_as_string(tmp_dir.path_join("index.html"))
	_assert_true(out_html.contains("<title>Test Web App</title>"), "injects custom title")
	_assert_true(out_html.contains('"executable":"index"'), "injects GODOT_CONFIG")
	_assert_true(out_html.contains('"index.wasm.part02"'), "injects chunk manifest")
	_assert_true(out_html.contains("const WASM_TOTAL_SIZE = 100;"), "injects total WASM size")

	# Asset size cap enforcement
	var html_f2 := FileAccess.open(tmp_dir.path_join("index.html"), FileAccess.WRITE)
	html_f2.store_string('<script>const GODOT_CONFIG = {"executable":"index"};</script>')
	html_f2.close()
	var wasm_f2 := FileAccess.open(tmp_dir.path_join("index.wasm"), FileAccess.WRITE)
	wasm_f2.store_buffer(wasm_bytes)
	wasm_f2.close()
	var cap_res := WorkersBuildClientCmd.chunk_and_package(tmp_dir, {
		"chunkBytes": 40,
		"assetLimitBytes": 10,
	})
	_assert_true(not bool(cap_res.get("ok", true)), "rejects assets exceeding Cloudflare limit")

	_assert_eq(WorkersCli.dispatch(PackedStringArray(["build-client", "--help"])), 0, "wfg build-client --help exits 0")

	WorkersPathUtil.remove_dir_recursive(tmp_dir)
