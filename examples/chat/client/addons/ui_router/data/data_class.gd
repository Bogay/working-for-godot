class_name DataClass
extends RefCounted

# wfg-lint-disable-next-line no-static-var — immutable script reflection metadata cache
static var _schema_cache: Dictionary = {} # Script -> Array[Dictionary]


func _init(initial: Dictionary = {}) -> void:
	if not initial.is_empty():
		apply_dict(initial)


static func get_schema_for_instance(instance: DataClass) -> Array[Dictionary]:
	var script: Script = instance.get_script()
	if script != null and _schema_cache.has(script):
		return _schema_cache[script]

	var fields: Array[Dictionary] = []
	for prop in instance.get_property_list():
		var usage: int = int(prop["usage"])
		if (usage & PROPERTY_USAGE_SCRIPT_VARIABLE) == 0:
			continue
		var prop_name: String = String(prop["name"])
		if prop_name.begins_with("_"):
			continue
		fields.append({
			"name": prop_name,
			"type": int(prop["type"]),
			"class_name": StringName(prop.get("class_name", &"")),
		})

	if script != null:
		_schema_cache[script] = fields
	return fields


static func create(script_cls: Script, data: Dictionary = {}) -> DataClass:
	if script_cls == null:
		return null
	var inst: Variant = script_cls.new()
	if not (inst is DataClass):
		push_error("[DataClass] Script does not extend DataClass: %s" % script_cls.resource_path)
		return null
	var dc := inst as DataClass
	if not data.is_empty():
		dc.apply_dict(data)
	return dc


static func from_json(script_cls: Script, json_str: String) -> DataClass:
	var parsed: Variant = JSON.parse_string(json_str)
	if not (parsed is Dictionary):
		return null
	return create(script_cls, parsed as Dictionary)


## Populates declared public script fields from a Dictionary.
## Unknown keys are ignored (whitelist behavior); missing keys retain their defaults.
func apply_dict(data: Dictionary) -> DataClass:
	var fields := get_schema_for_instance(self)
	for f in fields:
		var key: String = f["name"]
		if not data.has(key):
			continue
		var raw_val: Variant = data[key]
		var target_type: int = f["type"]
		var current_val: Variant = get(key)
		var coerced: Variant = _coerce_value(raw_val, target_type, current_val)
		if coerced != null or target_type == TYPE_NIL or target_type == TYPE_OBJECT:
			set(key, coerced)
	return self


static func _coerce_value(raw_val: Variant, target_type: int, current_val: Variant) -> Variant:
	if raw_val == null:
		return null

	match target_type:
		TYPE_NIL:
			return raw_val
		TYPE_BOOL:
			if raw_val is bool:
				return raw_val
			if raw_val is String:
				var s := (raw_val as String).strip_edges().to_lower()
				return s == "true" or s == "1" or s == "yes" or s == "on"
			return bool(raw_val)
		TYPE_INT:
			if raw_val is int:
				return raw_val
			if raw_val is float:
				return int(raw_val)
			return int(raw_val)
		TYPE_FLOAT:
			if raw_val is float or raw_val is int:
				return float(raw_val)
			return float(raw_val)
		TYPE_STRING:
			return String(raw_val)
		TYPE_STRING_NAME:
			return StringName(raw_val)
		TYPE_ARRAY:
			if raw_val is Array:
				return (raw_val as Array).duplicate(true)
			return current_val
		TYPE_DICTIONARY:
			if raw_val is Dictionary:
				return (raw_val as Dictionary).duplicate(true)
			return current_val
		TYPE_OBJECT:
			if raw_val is DataClass:
				return (raw_val as DataClass).clone()
			if raw_val is Dictionary and current_val is DataClass:
				var nested := (current_val as DataClass).clone()
				nested.apply_dict(raw_val as Dictionary)
				return nested
			return raw_val
		_:
			return raw_val


func to_dict() -> Dictionary:
	var out: Dictionary = {}
	var fields := get_schema_for_instance(self)
	for f in fields:
		var key: String = f["name"]
		out[key] = _serialize_value(get(key))
	return out


func to_json() -> String:
	return JSON.stringify(to_dict())


static func _serialize_value(val: Variant) -> Variant:
	if val is DataClass:
		return (val as DataClass).to_dict()
	if val is StringName:
		return String(val)
	if val is Array:
		var arr := []
		for item in val:
			arr.append(_serialize_value(item))
		return arr
	if val is Dictionary:
		var dict := {}
		for k in val:
			dict[String(k)] = _serialize_value(val[k])
		return dict
	return val


func clone() -> DataClass:
	var script: Script = get_script()
	if script == null:
		return new()
	var copy: DataClass = script.new()
	var fields := get_schema_for_instance(self)
	for f in fields:
		var key: String = f["name"]
		copy.set(key, _clone_value(get(key)))
	return copy


static func _clone_value(val: Variant) -> Variant:
	if val is DataClass:
		return (val as DataClass).clone()
	if val is Array:
		var arr := []
		for item in val:
			arr.append(_clone_value(item))
		return arr
	if val is Dictionary:
		var dict := {}
		for k in val:
			dict[k] = _clone_value(val[k])
		return dict
	return val


func equals(other: Variant) -> bool:
	if is_same(self, other):
		return true
	if other == null or not (other is DataClass):
		return false
	var other_dc := other as DataClass
	if get_script() != other_dc.get_script():
		return false

	var fields := get_schema_for_instance(self)
	for f in fields:
		var key: String = f["name"]
		if not _deep_equal(get(key), other_dc.get(key)):
			return false
	return true


static func _deep_equal(a: Variant, b: Variant) -> bool:
	if typeof(a) != typeof(b):
		return false
	if a is DataClass:
		return (a as DataClass).equals(b)
	if a is Array:
		var aa := a as Array
		var ba := b as Array
		if aa.size() != ba.size():
			return false
		for i in range(aa.size()):
			if not _deep_equal(aa[i], ba[i]):
				return false
		return true
	if a is Dictionary:
		var ad := a as Dictionary
		var bd := b as Dictionary
		if ad.size() != bd.size():
			return false
		for k in ad:
			if not bd.has(k) or not _deep_equal(ad[k], bd[k]):
				return false
		return true
	return a == b


func _to_string() -> String:
	var script: Script = get_script()
	var label := "DataClass"
	if script != null and not script.get_global_name().is_empty():
		label = String(script.get_global_name())
	return "%s(%s)" % [label, JSON.stringify(to_dict())]
