class_name UiEl
extends RefCounted

var _node: Control


func _init(p_node: Control) -> void:
	_node = p_node


func build() -> Control:
	return _node


func mount_into(parent: Node) -> Control:
	if parent != null and _node != null:
		parent.add_child(_node)
	return _node


# --- Identity & escape hatch ---

func id(p_name: String) -> UiEl:
	_node.name = p_name
	return self


## Escape hatch to configure the raw Godot Control directly.
func tap(fn: Callable) -> UiEl:
	if fn.is_valid():
		fn.call(_node)
	return self


# --- Layout, anchors & sizing ---

func full_rect() -> UiEl:
	_node.set_anchors_preset(Control.PRESET_FULL_RECT)
	return self


func min_size(w: float, h: float = 0.0) -> UiEl:
	_node.custom_minimum_size = Vector2(w, h)
	return self


func expand() -> UiEl:
	_node.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_node.size_flags_vertical = Control.SIZE_EXPAND_FILL
	return self


func expand_h() -> UiEl:
	_node.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return self


func expand_v() -> UiEl:
	_node.size_flags_vertical = Control.SIZE_EXPAND_FILL
	return self


func shrink_center() -> UiEl:
	_node.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	_node.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	return self


func gap(px: int) -> UiEl:
	if _node is GridContainer:
		_node.add_theme_constant_override("h_separation", px)
		_node.add_theme_constant_override("v_separation", px)
	else:
		_node.add_theme_constant_override("separation", px)
	return self


func padding(h: int, v: int = -1) -> UiEl:
	var vert := h if v < 0 else v
	_node.add_theme_constant_override("margin_left", h)
	_node.add_theme_constant_override("margin_right", h)
	_node.add_theme_constant_override("margin_top", vert)
	_node.add_theme_constant_override("margin_bottom", vert)
	return self


func align_begin() -> UiEl:
	if _node is BoxContainer:
		(_node as BoxContainer).alignment = BoxContainer.ALIGNMENT_BEGIN
	return self


func align_center() -> UiEl:
	if _node is BoxContainer:
		(_node as BoxContainer).alignment = BoxContainer.ALIGNMENT_CENTER
	return self


func align_end() -> UiEl:
	if _node is BoxContainer:
		(_node as BoxContainer).alignment = BoxContainer.ALIGNMENT_END
	return self


# --- Text, visual & input ---

func text(value: String) -> UiEl:
	if "text" in _node:
		_node.set("text", value)
	return self


func text_align(alignment: HorizontalAlignment) -> UiEl:
	if _node is Label:
		(_node as Label).horizontal_alignment = alignment
	return self


func autowrap(mode: TextServer.AutowrapMode = TextServer.AUTOWRAP_WORD_SMART) -> UiEl:
	if _node is Label:
		(_node as Label).autowrap_mode = mode
	elif _node is RichTextLabel:
		(_node as RichTextLabel).autowrap_mode = mode
	return self


func font_size(px: int) -> UiEl:
	_node.add_theme_font_size_override("font_size", px)
	return self


func font_color(color: Color) -> UiEl:
	_node.add_theme_color_override("font_color", color)
	return self


func theme_const(const_name: StringName, value: int) -> UiEl:
	_node.add_theme_constant_override(const_name, value)
	return self


func theme_color(color_name: StringName, color: Color) -> UiEl:
	_node.add_theme_color_override(color_name, color)
	return self


func modulate(color: Color) -> UiEl:
	_node.modulate = color
	return self


func mouse_stop() -> UiEl:
	_node.mouse_filter = Control.MOUSE_FILTER_STOP
	return self


func mouse_ignore() -> UiEl:
	_node.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return self


func visible(flag: bool) -> UiEl:
	_node.visible = flag
	return self


func disabled(flag: bool) -> UiEl:
	if _node is BaseButton:
		(_node as BaseButton).disabled = flag
	elif _node is LineEdit:
		(_node as LineEdit).editable = not flag
	return self


# --- Events ---

func on(signal_name: StringName, callback: Callable) -> UiEl:
	if _node.has_signal(signal_name):
		_node.connect(signal_name, callback)
	return self


func on_pressed(callback: Callable) -> UiEl:
	return on(&"pressed", callback)


func on_text_changed(callback: Callable) -> UiEl:
	return on(&"text_changed", callback)


func on_text_submitted(callback: Callable) -> UiEl:
	return on(&"text_submitted", callback)


func on_toggled(callback: Callable) -> UiEl:
	return on(&"toggled", callback)


# --- Leptos-style reactive bindings (auto-cleaned on node.tree_exiting) ---

func _bind_source(source: Variant, callback: Callable, immediate: bool = true) -> void:
	if source != null and source.has_method("bind_effect"):
		source.call("bind_effect", callback, _node, immediate)


func bind_text(source: Variant, formatter: Callable = Callable()) -> UiEl:
	var target := _node
	_bind_source(source, func(val: Variant) -> void:
		var out := String(formatter.call(val)) if formatter.is_valid() else str(val)
		if "text" in target:
			target.set("text", out)
	)
	return self


func bind_visible(source: Variant, predicate: Callable = Callable()) -> UiEl:
	var target := _node
	_bind_source(source, func(val: Variant) -> void:
		target.visible = bool(predicate.call(val)) if predicate.is_valid() else bool(val)
	)
	return self


func bind_disabled(source: Variant, predicate: Callable = Callable()) -> UiEl:
	var target := _node
	_bind_source(source, func(val: Variant) -> void:
		var is_disabled := bool(predicate.call(val)) if predicate.is_valid() else bool(val)
		if target is BaseButton:
			(target as BaseButton).disabled = is_disabled
		elif target is LineEdit:
			(target as LineEdit).editable = not is_disabled
	)
	return self


func bind_prop(prop_name: StringName, source: Variant, transform: Callable = Callable()) -> UiEl:
	var target := _node
	_bind_source(source, func(val: Variant) -> void:
		var next_val: Variant = transform.call(val) if transform.is_valid() else val
		target.set(prop_name, next_val)
	)
	return self


## Reactively renders an Array from a ReactiveVar/Computed using item_builder(item) -> UiEl|Node.
func bind_children(list_source: Variant, item_builder: Callable) -> UiEl:
	var target := _node
	_bind_source(list_source, func(items: Variant) -> void:
		for existing in target.get_children():
			target.remove_child(existing)
			existing.queue_free()
		if items is Array:
			for item in items:
				var built: Variant = item_builder.call(item)
				_append_child_to(target, built)
	)
	return self


# --- Children ---

static func _append_child_to(parent: Node, item: Variant) -> void:
	if item == null:
		return
	if item is UiEl:
		parent.add_child((item as UiEl).build())
	elif item is Node:
		parent.add_child(item as Node)
	elif item is PackedScene:
		parent.add_child((item as PackedScene).instantiate())


func child(item: Variant) -> UiEl:
	_append_child_to(_node, item)
	return self


func children(items: Array) -> UiEl:
	for item in items:
		_append_child_to(_node, item)
	return self
