class_name WorkersLintCmd
extends RefCounted

# Shared-isolate safety rules for server-side GDScript running in Cloudflare Workers.
# Each rule can be configured to "error", "warning", or "off" via godot.worker.json ("lint.rules")
# or suppressed inline with `# wfg-lint-disable-line [rule-id]` / `# wfg-lint-disable-next-line [rule-id]`.
const DEFAULT_RULES := {
	"no-static-var": "error",
	"no-scene-tree-root": "error",
	"no-global-groups": "error",
	"no-singleton-meta": "error",
	"no-file-write": "error",
	"no-global-timers": "warning",
}

const VALID_SEVERITIES := ["error", "warning", "off"]


static func _compile_regex(pattern: String) -> RegEx:
	var rx := RegEx.new()
	var err := rx.compile(pattern)
	if err != OK:
		push_error("[wfg lint] Failed to compile regex: %s (err=%d)" % [pattern, err])
	return rx


static func _build_rule_matchers() -> Array:
	return [
		{
			"id": "no-static-var",
			"target": "masked",
			"regex": _compile_regex("^\\s*static\\s+var\\b"),
			"message": "Mutable `static var` is shared across actors in the same isolate; store state on the actor Node or in CFStorage.sql.",
		},
		{
			"id": "no-scene-tree-root",
			"target": "masked",
			"regex": _compile_regex("\\bget_tree\\s*\\(\\s*\\)\\s*\\.\\s*(root\\b|get_root\\s*\\()|\\bEngine\\s*\\.\\s*get_main_loop\\s*\\("),
			"message": "Accessing SceneTree root can escape the actor subtree and affect sibling actors; use paths relative to the actor Node.",
		},
		{
			"id": "no-scene-tree-root",
			"target": "code",
			"regex": _compile_regex("\\b(get_node|get_node_or_null|has_node)\\s*\\(\\s*[\"']/root\\b|\\$/root\\b"),
			"message": "Absolute `/root` node paths can escape the actor subtree; use paths relative to the actor Node.",
		},
		{
			"id": "no-global-groups",
			"target": "masked",
			"regex": _compile_regex("\\b(add_to_group|remove_from_group|get_nodes_in_group|get_first_node_in_group|call_group|call_group_flags|notify_group|notify_group_flags|set_group|set_group_flags)\\s*\\("),
			"message": "SceneTree groups are shared across all actors in an isolate; organize entities as children of the actor Node instead.",
		},
		{
			"id": "no-singleton-meta",
			"target": "masked",
			"regex": _compile_regex("\\b(Engine|OS)\\s*\\.\\s*(set_meta|remove_meta)\\s*\\(|\\bProjectSettings\\s*\\.\\s*(set_setting|set_meta|clear)\\s*\\(|\\bget_tree\\s*\\(\\s*\\)\\s*\\.\\s*(set_meta|remove_meta)\\s*\\("),
			"message": "Mutating global singleton metadata or ProjectSettings leaks across actors; keep state on the actor Node or CFStorage.sql.",
		},
		{
			"id": "no-file-write",
			"target": "masked",
			"regex": _compile_regex("\\bFileAccess\\s*\\.\\s*open\\w*\\s*\\([^\\n]*\\bFileAccess\\s*\\.\\s*(WRITE|READ_WRITE|WRITE_READ)\\b|\\bDirAccess\\s*\\.\\s*(make_dir|make_dir_recursive|make_dir_absolute|make_dir_recursive_absolute|remove_absolute|rename_absolute)\\s*\\("),
			"message": "Filesystem writes are unavailable in Workers (-sFILESYSTEM=0); use CFStorage.sql or CFEnv bindings (KV/D1/R2).",
		},
		{
			"id": "no-global-timers",
			"target": "masked",
			"regex": _compile_regex("\\bget_tree\\s*\\(\\s*\\)\\s*\\.\\s*create_timer\\s*\\("),
			"message": "SceneTree.create_timer() is global to the isolate and does not survive hibernation; prefer actor tick counters or CFStorage.set_alarm().",
		},
	]


static func resolve_rule_config(lint_cfg: Variant) -> Dictionary:
	var rules: Dictionary = DEFAULT_RULES.duplicate()
	var enabled := true
	var strict := false

	if lint_cfg is bool:
		enabled = lint_cfg
	elif lint_cfg is Dictionary:
		if lint_cfg.has("enabled"):
			enabled = bool(lint_cfg["enabled"])
		if lint_cfg.has("strict"):
			strict = bool(lint_cfg["strict"])
		var overrides: Variant = lint_cfg.get("rules", null)
		if overrides is Dictionary:
			for rule_id in overrides.keys():
				var key := str(rule_id)
				var sev := str(overrides[rule_id]).to_lower().strip_edges()
				if sev in VALID_SEVERITIES:
					rules[key] = sev

	return {
		"enabled": enabled,
		"strict": strict,
		"rules": rules,
	}


static func _parse_disable_directive(comment: String, directive: String) -> Dictionary:
	var idx := comment.find(directive)
	if idx == -1:
		return {"active": false, "all": false, "rules": PackedStringArray()}
	var rest := comment.substr(idx + directive.length()).strip_edges()
	if rest.is_empty():
		return {"active": true, "all": true, "rules": PackedStringArray()}
	var parts := rest.replace(",", " ").split(" ", false)
	var rule_ids: PackedStringArray = []
	for part in parts:
		var token := part.strip_edges()
		if token.begins_with("--") or token.begins_with("#"):
			break
		if not token.is_empty():
			rule_ids.append(token)
	if rule_ids.is_empty():
		return {"active": true, "all": true, "rules": PackedStringArray()}
	return {"active": true, "all": false, "rules": rule_ids}


static func _is_suppressed(sup: Dictionary, rule_id: String) -> bool:
	if not bool(sup.get("active", false)):
		return false
	if bool(sup.get("all", false)):
		return true
	var ids: PackedStringArray = sup.get("rules", PackedStringArray())
	return rule_id in ids


# Splits a single GDScript line into:
# - code: line with `# ...` comment removed (preserving string contents)
# - masked: line with `# ...` comment removed and string interiors replaced by spaces
# - comment: the `# ...` comment text (without leading `#`), if any
# Tracks multi-line triple-quoted string state via `state["triple"]` ("", '"""', or "'''").
static func _scan_line(line: String, state: Dictionary) -> Dictionary:
	var n := line.length()
	var i := 0
	var code_chars: PackedStringArray = []
	var masked_chars: PackedStringArray = []
	var comment := ""
	var triple: String = str(state.get("triple", ""))
	var in_quote := ""

	while i < n:
		var ch := line[i]
		if not triple.is_empty():
			if i + 2 < n and line.substr(i, 3) == triple:
				code_chars.append(triple)
				masked_chars.append(triple)
				triple = ""
				i += 3
				continue
			code_chars.append(ch)
			masked_chars.append(" ")
			i += 1
			continue

		if not in_quote.is_empty():
			if ch == "\\" and i + 1 < n:
				code_chars.append(line.substr(i, 2))
				masked_chars.append("  ")
				i += 2
				continue
			if ch == in_quote:
				code_chars.append(ch)
				masked_chars.append(ch)
				in_quote = ""
				i += 1
				continue
			code_chars.append(ch)
			masked_chars.append(" ")
			i += 1
			continue

		if ch == "#":
			comment = line.substr(i + 1)
			break

		if (ch == "\"" or ch == "'") and i + 2 < n and line.substr(i, 3) == ch + ch + ch:
			triple = ch + ch + ch
			code_chars.append(triple)
			masked_chars.append(triple)
			i += 3
			continue

		if ch == "\"" or ch == "'":
			in_quote = ch
			code_chars.append(ch)
			masked_chars.append(ch)
			i += 1
			continue

		code_chars.append(ch)
		masked_chars.append(ch)
		i += 1

	state["triple"] = triple
	return {
		"code": "".join(code_chars),
		"masked": "".join(masked_chars),
		"comment": comment,
	}


static func lint_source(source: String, file_path: String = "<memory>", lint_cfg: Variant = null) -> Dictionary:
	var cfg := resolve_rule_config(lint_cfg)
	var rules: Dictionary = cfg["rules"]
	var strict: bool = bool(cfg["strict"])
	var diagnostics: Array = []

	if not bool(cfg["enabled"]):
		return {
			"ok": true,
			"errorCount": 0,
			"warningCount": 0,
			"diagnostics": diagnostics,
		}

	var matchers := _build_rule_matchers()
	var lines := source.split("\n")
	var scan_state := {"triple": ""}
	var next_line_sup := {"active": false, "all": false, "rules": PackedStringArray()}

	var error_count := 0
	var warning_count := 0

	for idx in range(lines.size()):
		var line_num := idx + 1
		var scanned := _scan_line(lines[idx], scan_state)
		var code: String = str(scanned["code"])
		var masked: String = str(scanned["masked"])
		var comment: String = str(scanned["comment"])

		var line_sup := _parse_disable_directive(comment, "wfg-lint-disable-line")
		var active_next_sup := next_line_sup
		next_line_sup = _parse_disable_directive(comment, "wfg-lint-disable-next-line")

		var reported_rules: Dictionary = {}
		for matcher in matchers:
			var rule_id: String = str(matcher["id"])
			var severity: String = str(rules.get(rule_id, "off"))
			if severity == "off" or reported_rules.has(rule_id):
				continue
			if _is_suppressed(line_sup, rule_id) or _is_suppressed(active_next_sup, rule_id):
				continue

			var subject: String = masked if str(matcher["target"]) == "masked" else code
			var rx: RegEx = matcher["regex"]
			var m := rx.search(subject)
			if m != null:
				reported_rules[rule_id] = true
				var eff_severity := "error" if (strict and severity == "warning") else severity
				if eff_severity == "error":
					error_count += 1
				else:
					warning_count += 1
				diagnostics.append({
					"file": file_path,
					"line": line_num,
					"column": m.get_start() + 1,
					"rule": rule_id,
					"severity": eff_severity,
					"message": str(matcher["message"]),
				})

	return {
		"ok": error_count == 0,
		"errorCount": error_count,
		"warningCount": warning_count,
		"diagnostics": diagnostics,
	}


static func lint_files(file_paths: PackedStringArray, lint_cfg: Variant = null, ignore_missing: bool = false) -> Dictionary:
	var cfg := resolve_rule_config(lint_cfg)
	var all_diags: Array = []
	var total_errors := 0
	var total_warnings := 0
	var checked_files: PackedStringArray = []

	if not bool(cfg["enabled"]):
		return {
			"ok": true,
			"checkedFiles": checked_files,
			"errorCount": 0,
			"warningCount": 0,
			"diagnostics": all_diags,
		}

	var seen: Dictionary = {}
	for raw_path in file_paths:
		var abs_path := WorkersPathUtil.normalize_path(raw_path)
		if seen.has(abs_path):
			continue
		seen[abs_path] = true

		if not FileAccess.file_exists(abs_path):
			if ignore_missing:
				continue
			total_errors += 1
			all_diags.append({
				"file": abs_path,
				"line": 1,
				"column": 1,
				"rule": "file-not-found",
				"severity": "error",
				"message": "Script file not found: %s" % abs_path,
			})
			continue

		checked_files.append(abs_path)
		var src := FileAccess.get_file_as_string(abs_path)
		var res := lint_source(src, abs_path, cfg)
		total_errors += int(res["errorCount"])
		total_warnings += int(res["warningCount"])
		for d in res["diagnostics"]:
			all_diags.append(d)

	return {
		"ok": total_errors == 0,
		"checkedFiles": checked_files,
		"errorCount": total_errors,
		"warningCount": total_warnings,
		"diagnostics": all_diags,
	}


static func collect_config_scripts(config_path: String, cwd: String = "") -> Dictionary:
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

	var files: PackedStringArray = []
	if cfg.has("httpScript") and cfg["httpScript"] != null and not str(cfg["httpScript"]).is_empty():
		files.append(WorkersPathUtil.resolve_path(project_dir, str(cfg["httpScript"])))

	var do_map: Variant = cfg.get("durableObjects", {})
	if do_map is Dictionary:
		for cls_key in do_map.keys():
			var spec: Variant = do_map[cls_key]
			if not (spec is Dictionary):
				continue
			var scripts_map: Variant = spec.get("scripts", {})
			if scripts_map is Dictionary:
				for res_key in scripts_map.keys():
					var rel_file := str(scripts_map[res_key])
					if not rel_file.is_empty():
						files.append(WorkersPathUtil.resolve_path(project_dir, rel_file))

	return {
		"ok": true,
		"files": files,
		"lintConfig": cfg.get("lint", null),
		"projectDir": project_dir,
	}


static func format_diagnostic(diag: Dictionary, cwd: String = "") -> String:
	var fpath := str(diag.get("file", "<memory>"))
	if not cwd.is_empty() and fpath != "<memory>":
		fpath = WorkersPathUtil.relative_path(cwd, fpath)
	var sev := str(diag.get("severity", "error")).to_upper()
	return "%s:%d:%d [%s] (%s) %s" % [
		fpath,
		int(diag.get("line", 1)),
		int(diag.get("column", 1)),
		sev,
		str(diag.get("rule", "unknown")),
		str(diag.get("message", "")),
	]
