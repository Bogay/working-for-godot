class_name UsernameRoute
extends ValueRoute

var _title: String = "Choose Display Name"
var _initial_name: String = ""
var _input: LineEdit


func _init(p_title: String = "Choose Display Name", p_initial_name: String = "") -> void:
	super._init("")
	_title = p_title
	_initial_name = p_initial_name
	transparent = true
	sync_url = false


static func ask(router: UiRouter, p_title: String = "Choose Display Name", p_initial_name: String = "") -> String:
	var route := UsernameRoute.new(p_title, p_initial_name)
	var result: Variant = await router.push_and_wait(route)
	return String(result) if result != null else ""


func _build_view(_match: RouteMatch, _router: UiRouter) -> Control:
	_input = Ui.input(_initial_name, "Enter your display name...") \
		.expand_h() \
		.on_text_submitted(_on_submit_text) \
		.build() as LineEdit

	var card := Ui.panel() \
		.min_size(380, 0) \
		.tap(_style_card) \
		.child(
			Ui.margin(20).child(
				Ui.vbox(14).children([
					Ui.label(_title).font_size(20).font_color(Color("#f8fafc")),
					Ui.label("Pick a name to join this chat room.").font_size(13).font_color(Color("#94a3b8")),
					_input,
					Ui.hbox(10).children([
						Ui.button("Cancel").on_pressed(_on_cancel),
						Ui.spacer(),
						Ui.button("Continue").on_pressed(_on_confirm),
					]),
				])
			)
		)

	return Ui.backdrop(Color(0.02, 0.03, 0.06, 0.72)) \
		.child(Ui.center().full_rect().child(card)) \
		.build()


func _style_card(node: Control) -> void:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color("#111827")
	sb.border_color = Color("#334155")
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(12)
	node.add_theme_stylebox_override("panel", sb)


func _on_enter() -> void:
	if _input != null and is_instance_valid(_input):
		_input.grab_focus()


func _on_submit_text(_text: String) -> void:
	_on_confirm()


func _on_confirm() -> void:
	var chosen := _input.text.strip_edges() if _input != null else ""
	if chosen.is_empty():
		return
	complete_with(chosen)


func _on_cancel() -> void:
	complete_with("")
