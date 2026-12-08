class_name WorkersCli
extends SceneTree

const VERSION := "0.1.0"


func _initialize() -> void:
	call_deferred("_main")


func _main() -> void:
	quit(dispatch(collect_cli_args()))


static func dispatch(args: PackedStringArray) -> int:
	if args.is_empty() or args[0] == "help" or args[0] == "-h" or args[0] == "--help":
		_print_usage()
		return 0

	var cmd := args[0]
	var rest := args.slice(1)

	if cmd == "--version" or cmd == "-v" or cmd == "version":
		print("wfg %s (working-for-godot / Godot %s)" % [VERSION, Engine.get_version_info().get("string", "4.x")])
		return 0

	if cmd == "build":
		return _run_build(rest)

	if cmd == "build-client":
		return _run_build_client(rest)

	if cmd == "lint":
		return _run_lint(rest)

	if cmd == "types":
		return _run_types(rest)

	if cmd == "link":
		return _run_link(rest)

	printerr("[wfg] Unknown command: %s" % cmd)
	_print_usage()
	return 1


static func collect_cli_args() -> PackedStringArray:
	var user_args := OS.get_cmdline_user_args()
	if not user_args.is_empty():
		return user_args
	# When exported as a standalone headless executable, users pass subcommands directly
	# without `--` (e.g. `./wfg build --config wfg.json`).
	var raw := OS.get_cmdline_args()
	var filtered: PackedStringArray = []
	var skip_next := false
	for arg in raw:
		if skip_next:
			skip_next = false
			continue
		if arg in ["--headless", "--quiet", "--verbose", "--no-window"]:
			continue
		if arg in ["--path", "-s", "--script", "--main-pack"]:
			skip_next = true
			continue
		if arg == "--":
			continue
		filtered.append(arg)
	return filtered


static func _print_usage() -> void:
	print("""wfg %s — Working for Godot: Pure GDScript CLI for Godot 4 + Cloudflare Workers

Usage:
  wfg <command> [options]

Commands:
  build         Generate Cloudflare Workers entry module (build/index.js) from wfg.json
  build-client  Export Godot Web client and chunk index.wasm for Cloudflare Static Assets
  lint          Lint server GDScript files for shared-isolate safety issues
  types         Generate typed GDScript bindings (cf_bindings.gd) from wrangler.jsonc
  link          Link static GDExtension archive(s) (.a) against a prebuilt Godot Workers linker kit
  help          Show this help message
  version       Show CLI version

Run `wfg <command> --help` for command-specific options.""" % VERSION)


static func _run_build(args: PackedStringArray) -> int:
	var config_path := "wfg.json"
	var out_path := ""
	var cwd := WorkersPathUtil.get_cwd()
	var build_opts := {
		"noLint": false,
		"lintStrict": false,
	}

	var i := 0
	while i < args.size():
		var arg := args[i]
		if arg == "-h" or arg == "--help":
			print("""Usage: wfg build [options]

Options:
  --config <path>   Path to wfg.json (default: wfg.json)
  --out <path>      Override output file path (default: build/index.js)
  --cwd <dir>       Working directory for resolving relative paths
  --no-lint         Skip GDScript shared-isolate linter during build
  --lint-strict     Treat linter warnings as errors""")
			return 0
		elif arg == "--config" and i + 1 < args.size():
			i += 1
			config_path = args[i]
		elif arg == "--out" and i + 1 < args.size():
			i += 1
			out_path = args[i]
		elif arg == "--cwd" and i + 1 < args.size():
			i += 1
			cwd = WorkersPathUtil.resolve_path(cwd, args[i])
		elif arg == "--no-lint":
			build_opts["noLint"] = true
		elif arg == "--lint-strict":
			build_opts["lintStrict"] = true
		else:
			printerr("[wfg build] Unknown argument: %s" % arg)
			return 1
		i += 1

	var res := WorkersBuildCmd.generate_worker_entry(config_path, out_path, cwd, build_opts)
	var lint_res: Variant = res.get("lint", null)
	if lint_res is Dictionary:
		for d in lint_res.get("diagnostics", []):
			printerr("[wfg lint] %s" % WorkersLintCmd.format_diagnostic(d, cwd))

	if not bool(res.get("ok", false)):
		printerr("[wfg build] Error: %s" % str(res.get("error", "unknown")))
		return 1

	var do_names: PackedStringArray = res.get("doClassNames", PackedStringArray())
	var exports_label := ", ".join(do_names) if not do_names.is_empty() else "none"
	print("[wfg build] Generated %s (DO exports: %s)" % [
		WorkersPathUtil.relative_path(cwd, str(res["outFile"])),
		exports_label,
	])
	return 0


static func _run_lint(args: PackedStringArray) -> int:
	var config_path := "wfg.json"
	var config_explicit := false
	var cwd := WorkersPathUtil.get_cwd()
	var strict := false
	var explicit_files: PackedStringArray = []

	var i := 0
	while i < args.size():
		var arg := args[i]
		if arg == "-h" or arg == "--help":
			print("""Usage: wfg lint [options] [file.gd ...]

Options:
  --config <path>   Lint scripts declared in wfg.json (default: wfg.json)
  --cwd <dir>       Working directory for resolving relative paths
  --strict          Treat linter warnings as errors

If one or more `.gd` files are passed, only those files are linted.""")
			return 0
		elif arg == "--config" and i + 1 < args.size():
			i += 1
			config_path = args[i]
			config_explicit = true
		elif arg == "--cwd" and i + 1 < args.size():
			i += 1
			cwd = WorkersPathUtil.resolve_path(cwd, args[i])
		elif arg == "--strict":
			strict = true
		elif arg.begins_with("-"):
			printerr("[wfg lint] Unknown argument: %s" % arg)
			return 1
		else:
			explicit_files.append(WorkersPathUtil.resolve_path(cwd, arg))
		i += 1

	var target_files: PackedStringArray = []
	var lint_cfg: Variant = null
	if not explicit_files.is_empty():
		target_files = explicit_files
		if config_explicit:
			var cfg_info := WorkersLintCmd.collect_config_scripts(config_path, cwd)
			if not bool(cfg_info.get("ok", false)):
				printerr("[wfg lint] Error: %s" % str(cfg_info.get("error", "unknown")))
				return 1
			lint_cfg = cfg_info.get("lintConfig", null)
	else:
		var cfg_info := WorkersLintCmd.collect_config_scripts(config_path, cwd)
		if not bool(cfg_info.get("ok", false)):
			printerr("[wfg lint] Error: %s" % str(cfg_info.get("error", "unknown")))
			return 1
		target_files = cfg_info.get("files", PackedStringArray())
		lint_cfg = cfg_info.get("lintConfig", null)

	var resolved_cfg := WorkersLintCmd.resolve_rule_config(lint_cfg)
	resolved_cfg["enabled"] = true
	if strict:
		resolved_cfg["strict"] = true

	var res := WorkersLintCmd.lint_files(target_files, resolved_cfg, false)
	for d in res.get("diagnostics", []):
		printerr("[wfg lint] %s" % WorkersLintCmd.format_diagnostic(d, cwd))

	var checked: PackedStringArray = res.get("checkedFiles", PackedStringArray())
	var errs := int(res.get("errorCount", 0))
	var warns := int(res.get("warningCount", 0))
	print("[wfg lint] Checked %d file(s): %d error(s), %d warning(s)" % [checked.size(), errs, warns])
	return 0 if bool(res.get("ok", false)) else 1


static func _run_types(args: PackedStringArray) -> int:
	var cwd := WorkersPathUtil.get_cwd()
	var opts := {
		"cwd": cwd,
		"wrangler": "",
		"config": "",
		"out": "src/cf_bindings.gd",
		"className": "CFBindings",
	}

	var i := 0
	while i < args.size():
		var arg := args[i]
		if arg == "-h" or arg == "--help":
			print("""Usage: wfg types [options]

Options:
  --wrangler <path>     Path to wrangler.jsonc / wrangler.json (default: auto-detect)
  --config <path>       Optional wfg.json for custom hostCallTypes
  --out <path>          Output GDScript file path (default: src/cf_bindings.gd)
  --class-name <name>   Generated GDScript class_name (default: CFBindings)
  --cwd <dir>           Working directory for resolving relative paths""")
			return 0
		elif arg == "--wrangler" and i + 1 < args.size():
			i += 1
			opts["wrangler"] = args[i]
		elif arg == "--config" and i + 1 < args.size():
			i += 1
			opts["config"] = args[i]
		elif arg == "--out" and i + 1 < args.size():
			i += 1
			opts["out"] = args[i]
		elif arg == "--class-name" and i + 1 < args.size():
			i += 1
			opts["className"] = args[i]
		elif arg == "--cwd" and i + 1 < args.size():
			i += 1
			cwd = WorkersPathUtil.resolve_path(cwd, args[i])
			opts["cwd"] = cwd
		else:
			printerr("[wfg types] Unknown argument: %s" % arg)
			return 1
		i += 1

	var res := WorkersTypesCmd.generate_types(opts)
	if not bool(res.get("ok", false)):
		printerr("[wfg types] Error: %s" % str(res.get("error", "unknown")))
		return 1

	var counts: Dictionary = res.get("counts", {})
	print("[wfg types] Generated %s (KV:%d D1:%d R2:%d DO:%d vars:%d hostCalls:%d)" % [
		WorkersPathUtil.relative_path(cwd, str(res["outFile"])),
		int(counts.get("kv", 0)),
		int(counts.get("d1", 0)),
		int(counts.get("r2", 0)),
		int(counts.get("do", 0)),
		int(counts.get("vars", 0)),
		int(counts.get("hostCalls", 0)),
	])
	return 0


static func _run_link(args: PackedStringArray) -> int:
	var cwd := WorkersPathUtil.get_cwd()
	var opts := {
		"cwd": cwd,
		"kit": "godot/bin/linker-kit",
		"out": "build/godot_workers",
		"exts": [],
		"extraLibs": [],
		"keepTemp": false,
	}

	var i := 0
	while i < args.size():
		var arg := args[i]
		if arg == "-h" or arg == "--help":
			print("""Usage: wfg link [options]

Options:
  --kit <dir>                       Path to prebuilt linker-kit directory (default: godot/bin/linker-kit)
  --ext [<name>:]<symbol>=<lib.a>   Statically linked GDExtension entry symbol and archive (repeatable)
  --extra-lib <lib.a>               Additional static library to link (repeatable)
  --out <prefix>                    Output file prefix for .js and .wasm (default: build/godot_workers)
  --cwd <dir>                       Working directory for resolving relative paths
  --keep-temp                       Keep generated gdext_registry.c in temp dir""")
			return 0
		elif arg == "--kit" and i + 1 < args.size():
			i += 1
			opts["kit"] = args[i]
		elif arg == "--out" and i + 1 < args.size():
			i += 1
			opts["out"] = args[i]
		elif arg == "--cwd" and i + 1 < args.size():
			i += 1
			cwd = WorkersPathUtil.resolve_path(cwd, args[i])
			opts["cwd"] = cwd
		elif arg == "--ext" and i + 1 < args.size():
			i += 1
			var parsed := WorkersLinkCmd.parse_ext_spec(args[i], cwd)
			if not bool(parsed.get("ok", false)):
				printerr("[wfg link] Error: %s" % str(parsed.get("error", "unknown")))
				return 1
			opts["exts"].append(parsed)
		elif arg == "--extra-lib" and i + 1 < args.size():
			i += 1
			opts["extraLibs"].append(WorkersPathUtil.resolve_path(cwd, args[i]))
		elif arg == "--keep-temp":
			opts["keepTemp"] = true
		else:
			printerr("[wfg link] Unknown argument: %s" % arg)
			return 1
		i += 1

	var res := WorkersLinkCmd.link_workers_wasm(opts)
	if not bool(res.get("ok", false)):
		printerr("[wfg link] Error: %s" % str(res.get("error", "unknown")))
		return 1

	var raw_mib := float(res["wasmSize"]) / (1024.0 * 1024.0)
	var gz_mib := float(res["gzipSize"]) / (1024.0 * 1024.0)
	print("[wfg link] Linked %s (%.2f MiB raw, %.2f MiB gzip) with %d static GDExtension(s) in %.2fs" % [
		WorkersPathUtil.relative_path(cwd, str(res["outWasm"])),
		raw_mib,
		gz_mib,
		int(res["extCount"]),
		float(res["elapsedSec"]),
	])
	return 0


static func _run_build_client(args: PackedStringArray) -> int:
	var cwd := WorkersPathUtil.get_cwd()
	var opts := {
		"project": "client",
		"out": "public",
		"preset": "Web",
		"loader": "",
		"title": "Working for Godot — Web Client",
		"chunkBytes": WorkersBuildClientCmd.DEFAULT_CHUNK_BYTES,
		"fetchTemplate": false,
	}

	var i := 0
	while i < args.size():
		var arg := args[i]
		if arg == "-h" or arg == "--help":
			print("""Usage: wfg build-client [options]

Export a Godot Web client and split index.wasm into chunks <= 25 MiB for Cloudflare Static Assets.

Options:
  --project <dir>    Path to Godot client project directory (default: client)
  --out <dir>        Output directory for static assets (default: public)
  --preset <name>    Godot export preset name (default: Web)
  --loader <file>    Custom HTML loader template (default: built-in chunked loader)
  --title <text>     Page title for the built-in loader template
  --chunk-mb <int>   WASM chunk size in MiB (default: 16)
  --fetch-template   Auto-download missing Godot Web export template via HTTP Range
  --cwd <dir>        Working directory for resolving relative paths""")
			return 0
		elif arg == "--project" and i + 1 < args.size():
			i += 1
			opts["project"] = args[i]
		elif arg == "--out" and i + 1 < args.size():
			i += 1
			opts["out"] = args[i]
		elif arg == "--preset" and i + 1 < args.size():
			i += 1
			opts["preset"] = args[i]
		elif arg == "--loader" and i + 1 < args.size():
			i += 1
			opts["loader"] = args[i]
		elif arg == "--title" and i + 1 < args.size():
			i += 1
			opts["title"] = args[i]
		elif arg == "--chunk-mb" and i + 1 < args.size():
			i += 1
			opts["chunkBytes"] = max(1, int(args[i])) * 1024 * 1024
		elif arg == "--fetch-template":
			opts["fetchTemplate"] = true
		elif arg == "--cwd" and i + 1 < args.size():
			i += 1
			cwd = WorkersPathUtil.resolve_path(cwd, args[i])
		else:
			printerr("[wfg build-client] Unknown argument: %s" % arg)
			return 1
		i += 1

	var res := WorkersBuildClientCmd.build_web_client(opts, cwd)
	if not bool(res.get("ok", false)):
		printerr("[wfg build-client] Error: %s" % str(res.get("error", "unknown")))
		return 1

	print("[wfg build-client] Client WASM SHA-256: %s (%d chunk(s))" % [str(res["sha256"]), res["parts"].size()])
	for item in res["files"]:
		var rel := WorkersPathUtil.relative_path(cwd, str(item["path"]))
		var sz := int(item["size"])
		print("  - %s: %d bytes (%.2f MiB)" % [rel, sz, float(sz) / (1024.0 * 1024.0)])
	print("[wfg build-client] Build complete (all assets <= 25 MiB).")
	return 0
