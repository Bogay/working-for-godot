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
	_test_build_cmd()
	_test_build_cmd_embedded_runtime()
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

	var cfg_path := tmp_dir.path_join("godot.worker.json")
	var cfg := {
		"runtime": "../runtime/src/index.js",
		"wasm": "./dist/godot_workers.wasm",
		"wasmGlue": "./dist/godot_workers.js",
		"httpScript": "./src/http.gd",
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
	_assert_true(code.contains('import _gdScript1 from "../src/server.gd";'), "imports DO script as _gdScript1")
	_assert_eq(code.count('from "../src/http.gd"'), 1, "deduplicates repeated script imports")
	_assert_true(code.contains("httpScript: _gdScript0,"), "wires httpScript to _gdScript0")
	_assert_true(code.contains('"res://server.gd": _gdScript1,'), "wires DO server script to _gdScript1")
	_assert_true(code.contains('"res://shared.gd": _gdScript0,'), "reuses _gdScript0 for shared script")
	_assert_true(code.contains("authPresets.jwt("), "renders jwt auth preset")
	_assert_true(code.contains("export const { GameRoom } = durableObjects;"), "exports GameRoom DO")
	_assert_true(code.contains("export default worker;"), "exports default worker")
	_assert_true(code.contains("tickMs: 16,"), "renders integer tickMs")
	_assert_true(FileAccess.file_exists(tmp_dir.path_join("build/index.js")), "writes build/index.js")
	_assert_true(not bool(res.get("emittedRuntime", true)), "explicit runtime should not emit embedded runtime")

	WorkersPathUtil.remove_dir_recursive(tmp_dir)


func _test_build_cmd_embedded_runtime() -> void:
	var project_root := WorkersPathUtil.normalize_path(ProjectSettings.globalize_path("res://"))
	var tmp_dir := project_root.path_join(".tmp_cli_embed_test_%d" % OS.get_process_id())
	WorkersPathUtil.ensure_dir(tmp_dir)

	var cfg_path := tmp_dir.path_join("godot.worker.json")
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
