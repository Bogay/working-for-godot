class_name SidebarIsland
extends UiIsland

var _store: EdgeArenaStore


func _init(p_store: EdgeArenaStore = null) -> void:
	_store = p_store
	position = Vector2(832, 70)
	size = Vector2(212, 500)


func render() -> Variant:
	if _store == null:
		return null
	return Ui.panel().full_rect().child(
		Ui.margin(10, 10).child(
			Ui.vbox(8).children([
				Ui.label().bind_text(_store.stats_text),
				Ui.label("LEADERBOARD"),
				Ui.label().autowrap().min_size(0, 190).bind_text(_store.leaderboard_text),
				Ui.label("EVENTS"),
				Ui.label().autowrap().expand_v().bind_text(_store.events_text),
			])
		)
	)
