class_name WfgRouteMatch
extends RefCounted

## Headless-safe URL pattern matcher supporting :param segments, *wildcard
## catch-alls, query parsing, and URL formatting. Compatible with ui_router's
## RouteMatch semantics so client and server share the exact same URL rules.

var pattern: String = ""
var path: String = "/"
var params: Dictionary = {}
var query: Dictionary = {}


func _init(
	p_pattern: String = "",
	p_path: String = "/",
	p_params: Dictionary = {},
	p_query: Dictionary = {}
) -> void:
	pattern = p_pattern
	path = p_path
	params = p_params
	query = p_query


static func normalize_path(raw_path: String) -> String:
	var p := raw_path.strip_edges()
	if p.is_empty():
		return "/"
	# Strip scheme + authority if a full URL was passed (e.g. "https://example.com/a/b")
	var scheme_idx := p.find("://")
	if scheme_idx != -1:
		var slash_idx := p.find("/", scheme_idx + 3)
		p = p.substr(slash_idx) if slash_idx != -1 else "/"
	if not p.begins_with("/"):
		p = "/" + p
	while p.length() > 1 and p.ends_with("/"):
		p = p.substr(0, p.length() - 1)
	return p


static func parse_url(raw_url: String) -> Dictionary:
	var trimmed := raw_url.strip_edges()
	var hash_idx := trimmed.find("#")
	if hash_idx != -1:
		trimmed = trimmed.substr(0, hash_idx)

	var path_part := trimmed
	var query_part := ""
	var q_idx := trimmed.find("?")
	if q_idx != -1:
		path_part = trimmed.substr(0, q_idx)
		query_part = trimmed.substr(q_idx + 1)

	var query_dict: Dictionary = {}
	if not query_part.is_empty():
		for pair in query_part.split("&", false):
			var eq_idx := pair.find("=")
			if eq_idx == -1:
				var k := pair.replace("+", " ").uri_decode()
				if not k.is_empty():
					query_dict[k] = ""
			else:
				var k := pair.substr(0, eq_idx).replace("+", " ").uri_decode()
				var v := pair.substr(eq_idx + 1).replace("+", " ").uri_decode()
				if not k.is_empty():
					query_dict[k] = v

	return {
		"path": normalize_path(path_part),
		"query": query_dict,
	}


static func build_url(raw_path: String, query_dict: Dictionary = {}) -> String:
	var p := normalize_path(raw_path)
	if query_dict.is_empty():
		return p

	var keys := query_dict.keys()
	keys.sort()
	var parts := PackedStringArray()
	for k in keys:
		var ks := str(k).uri_encode()
		var vs := str(query_dict[k]).uri_encode()
		parts.append("%s=%s" % [ks, vs])
	return "%s?%s" % [p, "&".join(parts)]


static func format_pattern(p_pattern: String, data: Dictionary, omit_defaults: Dictionary = {}) -> String:
	var norm_pattern := normalize_path(p_pattern)
	var pat_segs := _split_segments(norm_pattern)
	var out_segs := PackedStringArray()
	var consumed_keys: Dictionary = {}

	for seg in pat_segs:
		if seg.begins_with(":"):
			var pname := seg.substr(1)
			consumed_keys[pname] = true
			out_segs.append(str(data.get(pname, "")).uri_encode())
		elif seg.begins_with("*"):
			var wname := seg.substr(1)
			if wname.is_empty():
				wname = "wildcard"
			consumed_keys[wname] = true
			var raw_rest := str(data.get(wname, ""))
			for part in raw_rest.split("/", false):
				out_segs.append(part.uri_encode())
		else:
			out_segs.append(seg)

	var built_path := "/" + "/".join(out_segs) if not out_segs.is_empty() else "/"
	var query_dict: Dictionary = {}
	for k in data:
		var ks := String(k)
		if consumed_keys.has(ks):
			continue
		var val: Variant = data[k]
		if val == null:
			continue
		if omit_defaults.has(ks) and typeof(val) == typeof(omit_defaults[ks]) and val == omit_defaults[ks]:
			continue
		query_dict[ks] = val

	return build_url(built_path, query_dict)


static func join_paths(prefix: String, sub_path: String) -> String:
	var norm_prefix := normalize_path(prefix)
	var norm_sub := normalize_path(sub_path)
	if norm_prefix == "/":
		return norm_sub
	if norm_sub == "/":
		return norm_prefix
	return norm_prefix + norm_sub


static func _split_segments(norm_path: String) -> PackedStringArray:
	if norm_path == "/":
		return PackedStringArray()
	return norm_path.substr(1).split("/", false)


static func match_pattern(p_pattern: String, raw_url: String) -> RefCounted:
	var parsed := parse_url(raw_url)
	var target_path: String = parsed["path"]
	var query_dict: Dictionary = parsed["query"]
	if p_pattern == "*" or p_pattern == "/*":
		return new(p_pattern, target_path, { "wildcard": target_path.substr(1) }, query_dict)

	var norm_pattern := normalize_path(p_pattern)
	var pat_segs := _split_segments(norm_pattern)
	var path_segs := _split_segments(target_path)
	var matched_params: Dictionary = {}

	var i := 0
	while i < pat_segs.size():
		var seg := pat_segs[i]
		if seg.begins_with("*"):
			var param_name := seg.substr(1)
			if param_name.is_empty():
				param_name = "wildcard"
			var rest := PackedStringArray()
			for j in range(i, path_segs.size()):
				rest.append(path_segs[j].uri_decode())
			matched_params[param_name] = "/".join(rest)
			return new(norm_pattern, target_path, matched_params, query_dict)

		if i >= path_segs.size():
			return null

		if seg.begins_with(":"):
			var pname := seg.substr(1)
			matched_params[pname] = path_segs[i].uri_decode()
		elif seg != path_segs[i]:
			return null

		i += 1

	if path_segs.size() != pat_segs.size():
		return null

	return new(norm_pattern, target_path, matched_params, query_dict)
