class_name WorkersPathUtil
extends RefCounted


static func get_cwd() -> String:
	var pwd := OS.get_environment("PWD")
	if not pwd.is_empty() and DirAccess.dir_exists_absolute(pwd):
		return normalize_path(pwd)
	var da := DirAccess.open(".")
	if da != null:
		return normalize_path(da.get_current_dir())
	return normalize_path(ProjectSettings.globalize_path("res://"))


static func normalize_path(p_path: String) -> String:
	var s := p_path.replace("\\", "/").simplify_path()
	if s.length() > 1 and s.ends_with("/"):
		s = s.trim_suffix("/")
	return s


static func is_absolute(p_path: String) -> bool:
	var s := p_path.replace("\\", "/")
	if s.begins_with("/"):
		return true
	# Windows drive letter e.g. C:/...
	if s.length() >= 3 and s[1] == ":" and s[2] == "/":
		return true
	return false


static func resolve_path(base_dir: String, target: String) -> String:
	if target.is_empty():
		return normalize_path(base_dir)
	if is_absolute(target):
		return normalize_path(target)
	return normalize_path(base_dir.path_join(target))


static func relative_path(from_dir: String, target_path: String) -> String:
	var from_norm := normalize_path(from_dir)
	var target_norm := normalize_path(target_path)

	var from_parts := _split_parts(from_norm)
	var target_parts := _split_parts(target_norm)

	var common := 0
	var max_common := mini(from_parts.size(), target_parts.size())
	while common < max_common and from_parts[common] == target_parts[common]:
		common += 1

	var rel_parts: PackedStringArray = []
	for _i in range(common, from_parts.size()):
		rel_parts.append("..")
	for j in range(common, target_parts.size()):
		rel_parts.append(target_parts[j])

	if rel_parts.is_empty():
		return "."
	return "/".join(rel_parts)


static func to_posix_import(from_dir: String, target_path: String) -> String:
	var rel := relative_path(from_dir, target_path)
	if rel.begins_with("."):
		return rel
	return "./" + rel


static func ensure_dir(dir_path: String) -> Error:
	return DirAccess.make_dir_recursive_absolute(normalize_path(dir_path))


static func remove_dir_recursive(dir_path: String) -> Error:
	var norm := normalize_path(dir_path)
	var da := DirAccess.open(norm)
	if da == null:
		return OK
	da.list_dir_begin()
	var name := da.get_next()
	while not name.is_empty():
		if name != "." and name != "..":
			var child := norm.path_join(name)
			if da.current_is_dir():
				var sub_err := remove_dir_recursive(child)
				if sub_err != OK:
					da.list_dir_end()
					return sub_err
			else:
				var rm_err := DirAccess.remove_absolute(child)
				if rm_err != OK:
					da.list_dir_end()
					return rm_err
		name = da.get_next()
	da.list_dir_end()
	return DirAccess.remove_absolute(norm)


static func _split_parts(norm_path: String) -> PackedStringArray:
	var parts: PackedStringArray = []
	for seg in norm_path.split("/", false):
		parts.append(seg)
	return parts
