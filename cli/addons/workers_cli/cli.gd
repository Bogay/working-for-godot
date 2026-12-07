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
	# without `--` (e.g. `./wfg build --config godot.worker.json`).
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
  build   Generate Cloudflare Workers entry module (build/index.js) from godot.worker.json
  link    Link static GDExtension archive(s) (.a) against a prebuilt Godot Workers linker kit
  help    Show this help message
  version Show CLI version

Run `wfg <command> --help` for command-specific options.""" % VERSION)


static func _run_build(args: PackedStringArray) -> int:
	var config_path := "godot.worker.json"
	var out_path := ""
	var cwd := WorkersPathUtil.get_cwd()

	var i := 0
	while i < args.size():
		var arg := args[i]
		if arg == "-h" or arg == "--help":
			print("""Usage: wfg build [options]

Options:
  --config <path>   Path to godot.worker.json (default: godot.worker.json)
  --out <path>      Override output file path (default: build/index.js)
  --cwd <dir>       Working directory for resolving relative paths""")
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
		else:
			printerr("[wfg build] Unknown argument: %s" % arg)
			return 1
		i += 1

	var res := WorkersBuildCmd.generate_worker_entry(config_path, out_path, cwd)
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
