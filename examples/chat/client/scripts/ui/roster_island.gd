class_name RosterIsland
extends UiIsland

var _title: Label
var _list: VBoxContainer


func render() -> Variant:
	_title = Ui.label("Online (0)").font_size(14).font_color(Color("#f8fafc")).build() as Label
	_list = Ui.vbox(6).expand_h().build() as VBoxContainer

	return Ui.panel() \
		.full_rect() \
		.tap(_style_roster) \
		.child(
			Ui.margin(12).child(
				Ui.vbox(10).children([
					_title,
					Ui.scroll().expand().child(_list),
				])
			)
		)


func _style_roster(node: Control) -> void:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color("#0f172a")
	sb.border_color = Color("#1e293b")
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(10)
	node.add_theme_stylebox_override("panel", sb)


func _on_hydrate(initial_props: Variant) -> void:
	_render_roster(initial_props)


func _on_sync_remote(snapshot: Variant) -> void:
	_render_roster(snapshot)


func _render_roster(state: Variant) -> void:
	if _list == null or not (state is Dictionary):
		return
	var d := state as Dictionary
	var members: Array = d.get("members", [])
	var self_id := int(d.get("my_peer_id", 0))

	_title.text = "Online (%d)" % members.size()

	for child in _list.get_children():
		_list.remove_child(child)
		child.queue_free()

	if members.is_empty():
		_list.add_child(Ui.label("No one here yet").font_size(12).font_color(Color("#64748b")).build())
		return

	for item in members:
		if not (item is ChatMember):
			continue
		var m := item as ChatMember
		var tags := ""
		if m.verified:
			tags += " ✓"
		if m.peer_id == self_id:
			tags += " (you)"
		if m.typing:
			tags += " ..."
		var col := Color("#38bdf8") if m.peer_id == self_id else Color("#e2e8f0")
		_list.add_child(
			Ui.label("%s%s" % [m.name, tags])
				.font_size(13)
				.font_color(col)
				.build()
		)
