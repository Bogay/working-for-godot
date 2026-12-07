class_name ComposerIsland
extends UiIsland

var _input: LineEdit
var _send_btn: Button
var _typing_label: Label
var _is_connected: bool = false
var _was_typing: bool = false


func render() -> Variant:
	_input = Ui.input("", "Type a message and press Enter...") \
		.expand_h() \
		.build() as LineEdit

	_send_btn = Ui.button("Send") \
		.min_size(88, 36) \
		.build() as Button

	_typing_label = Ui.label("") \
		.font_size(12) \
		.font_color(Color("#94a3b8")) \
		.visible(false) \
		.build() as Label

	return Ui.vbox(6).full_rect().children([
		_typing_label,
		Ui.hbox(8).children([
			_input,
			_send_btn,
		]),
	])


func _bind_local_signals() -> void:
	_input.text_submitted.connect(_on_submit)
	_input.text_changed.connect(_on_text_changed)
	_send_btn.pressed.connect(_on_send_pressed)


func _on_hydrate(initial_props: Variant) -> void:
	_apply_state(initial_props)


func _on_sync_remote(snapshot: Variant) -> void:
	_apply_state(snapshot)


func _apply_state(state: Variant) -> void:
	if not (state is Dictionary):
		return
	var d := state as Dictionary
	_is_connected = bool(d.get("connected", false))
	var typing_text := String(d.get("typing_summary", ""))

	# Local transient draft in _input.text is NEVER overwritten by remote state syncs!
	if _input != null:
		_input.editable = _is_connected
		_input.placeholder_text = "Type a message and press Enter..." if _is_connected else "Connecting to room..."
	if _send_btn != null:
		_send_btn.disabled = not _is_connected
	if _typing_label != null:
		_typing_label.text = typing_text
		_typing_label.visible = not typing_text.is_empty()


func _on_text_changed(new_text: String) -> void:
	var now_typing := not new_text.strip_edges().is_empty()
	if now_typing != _was_typing:
		_was_typing = now_typing
		emit_intent(&"set_typing", { "typing": now_typing })


func _on_send_pressed() -> void:
	if _input != null:
		_on_submit(_input.text)


func _on_submit(raw_text: String) -> void:
	var clean := raw_text.strip_edges()
	if clean.is_empty() or not _is_connected:
		return
	_input.text = ""
	if _was_typing:
		_was_typing = false
		emit_intent(&"set_typing", { "typing": false })
	emit_intent(&"send_message", { "text": clean })
