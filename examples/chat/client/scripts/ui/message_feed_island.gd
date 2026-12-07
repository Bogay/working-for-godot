class_name MessageFeedIsland
extends UiIsland

var _scroll: ScrollContainer
var _list: VBoxContainer


func render() -> Variant:
	_list = Ui.vbox(8).expand_h().build() as VBoxContainer

	_scroll = Ui.scroll() \
		.expand() \
		.child(_list) \
		.build() as ScrollContainer

	return Ui.panel() \
		.full_rect() \
		.tap(_style_feed) \
		.child(Ui.margin(12).child(_scroll))


func _style_feed(node: Control) -> void:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color("#0b1220")
	sb.border_color = Color("#1e293b")
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(10)
	node.add_theme_stylebox_override("panel", sb)


func _on_hydrate(initial_props: Variant) -> void:
	_render_messages(initial_props)


func _on_sync_remote(snapshot: Variant) -> void:
	_render_messages(snapshot)


func _render_messages(state: Variant) -> void:
	if _list == null or not (state is Dictionary):
		return
	var d := state as Dictionary
	var msgs: Array = d.get("messages", [])
	var my_name := String(d.get("username", ""))

	for child in _list.get_children():
		_list.remove_child(child)
		child.queue_free()

	if msgs.is_empty():
		_list.add_child(
			Ui.label("No messages yet. Say hello!")
				.font_size(13)
				.font_color(Color("#64748b"))
				.build()
		)
		return

	for item in msgs:
		if not (item is ChatMessage):
			continue
		var msg := item as ChatMessage
		if msg.kind == "system":
			_list.add_child(
				Ui.label("• %s" % msg.text)
					.font_size(12)
					.font_color(Color("#94a3b8"))
					.autowrap(TextServer.AUTOWRAP_WORD_SMART)
					.build()
			)
		else:
			var is_mine := msg.sender == my_name and not my_name.is_empty()
			var sender_color := Color("#38bdf8") if is_mine else Color("#34d399")
			var badge := " [verified]" if msg.verified else ""
			var card_bg := Color("#16233a") if is_mine else Color("#111b2e")
			_list.add_child(
				Ui.panel()
					.tap(_make_card_styler(card_bg))
					.child(
						Ui.margin(8).child(
							Ui.vbox(3).children([
								Ui.label("%s%s" % [msg.sender, badge]).font_size(12).font_color(sender_color),
								Ui.label(msg.text).font_size(14).font_color(Color("#e2e8f0")).autowrap(TextServer.AUTOWRAP_WORD_SMART),
							])
						)
					)
					.build()
			)

	call_deferred("_scroll_to_bottom")


func _make_card_styler(bg_col: Color) -> Callable:
	return func(node: Control) -> void:
		var sb := StyleBoxFlat.new()
		sb.bg_color = bg_col
		sb.border_color = Color("#1e293b")
		sb.set_border_width_all(1)
		sb.set_corner_radius_all(8)
		node.add_theme_stylebox_override("panel", sb)


func _scroll_to_bottom() -> void:
	if _scroll != null and is_instance_valid(_scroll):
		var vbar := _scroll.get_v_scroll_bar()
		if vbar != null:
			_scroll.scroll_vertical = int(vbar.max_value)
