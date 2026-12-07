class_name Ui
extends RefCounted

## GPUI / Leptos-inspired declarative builder factories around Godot's built-in Control nodes.
## Every factory returns a lightweight UiEl that builds a real Godot Control tree.


static func wrap(node: Control) -> UiEl:
	return UiEl.new(node)


# --- Containers ---

static func vbox(separation: int = -1) -> UiEl:
	var el := UiEl.new(VBoxContainer.new())
	if separation >= 0:
		el.gap(separation)
	return el


static func hbox(separation: int = -1) -> UiEl:
	var el := UiEl.new(HBoxContainer.new())
	if separation >= 0:
		el.gap(separation)
	return el


static func grid(columns: int = 2, h_sep: int = -1, v_sep: int = -1) -> UiEl:
	var g := GridContainer.new()
	g.columns = columns
	if h_sep >= 0:
		g.add_theme_constant_override("h_separation", h_sep)
	if v_sep >= 0:
		g.add_theme_constant_override("v_separation", v_sep)
	return UiEl.new(g)


static func center() -> UiEl:
	return UiEl.new(CenterContainer.new())


static func margin(h: int = 0, v: int = -1) -> UiEl:
	return UiEl.new(MarginContainer.new()).padding(h, v)


static func margin_all(left: int, top: int, right: int, bottom: int) -> UiEl:
	var m := MarginContainer.new()
	m.add_theme_constant_override("margin_left", left)
	m.add_theme_constant_override("margin_top", top)
	m.add_theme_constant_override("margin_right", right)
	m.add_theme_constant_override("margin_bottom", bottom)
	return UiEl.new(m)


static func panel() -> UiEl:
	return UiEl.new(PanelContainer.new())


static func scroll() -> UiEl:
	return UiEl.new(ScrollContainer.new())


static func spacer() -> UiEl:
	return UiEl.new(Control.new()).expand()


static func rect(color: Color = Color.WHITE) -> UiEl:
	var r := ColorRect.new()
	r.color = color
	return UiEl.new(r)


static func backdrop(color: Color = Color(0.0, 0.0, 0.0, 0.6)) -> UiEl:
	return rect(color).full_rect().mouse_stop()


# --- Widgets ---

static func label(p_text: String = "") -> UiEl:
	var l := Label.new()
	l.text = p_text
	return UiEl.new(l)


static func rich_text(bbcode: String = "") -> UiEl:
	var r := RichTextLabel.new()
	r.bbcode_enabled = true
	r.fit_content = true
	r.text = bbcode
	return UiEl.new(r)


static func button(p_text: String = "") -> UiEl:
	var b := Button.new()
	b.text = p_text
	return UiEl.new(b)


static func input(p_text: String = "", placeholder: String = "") -> UiEl:
	var e := LineEdit.new()
	e.text = p_text
	e.placeholder_text = placeholder
	return UiEl.new(e)


static func checkbox(p_text: String = "", pressed: bool = false) -> UiEl:
	var c := CheckBox.new()
	c.text = p_text
	c.button_pressed = pressed
	return UiEl.new(c)


static func progress(p_value: float = 0.0, max_value: float = 100.0) -> UiEl:
	var p := ProgressBar.new()
	p.max_value = max_value
	p.value = p_value
	return UiEl.new(p)


static func hsep() -> UiEl:
	return UiEl.new(HSeparator.new())


static func vsep() -> UiEl:
	return UiEl.new(VSeparator.new())
