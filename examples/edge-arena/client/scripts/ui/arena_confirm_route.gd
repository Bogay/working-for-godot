class_name ArenaConfirmRoute
extends ValueRoute

var prompt_text: String = ""


func _init(p_prompt_text: String = "Leave current room?") -> void:
	super._init(false, null, Callable(), true, false)
	prompt_text = p_prompt_text


static func ask(p_router: UiRouter, p_prompt_text: String) -> bool:
	var route := ArenaConfirmRoute.new(p_prompt_text)
	return bool(await p_router.push_and_wait(route))


func build() -> Node:
	return Ui.backdrop(Color(0.0, 0.0, 0.0, 0.65)).child(
		Ui.center().full_rect().child(
			Ui.panel().min_size(340, 140).child(
				Ui.margin(20, 16).child(
					Ui.vbox(16).children([
						Ui.label(prompt_text).autowrap(),
						Ui.hbox(10).align_end().children([
							Ui.button("Stay").on_pressed(func() -> void: complete_with(false)),
							Ui.button("Leave").on_pressed(func() -> void: complete_with(true)),
						]),
					])
				)
			)
		)
	).build()
