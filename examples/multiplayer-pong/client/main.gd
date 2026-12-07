extends Node2D

# Stock Godot WebSocketMultiplayerPeer client for the working-for-godot Pong server.
# Node name must be `Main` to match the DO server's SceneTree path for @rpc.

const FIELD_WIDTH := 640.0
const FIELD_HEIGHT := 400.0
const PADDLE_LEFT_X := 67.0
const PADDLE_RIGHT_X := 573.0
const PADDLE_HALF_W := 4.0
const PADDLE_HALF_H := 16.0
const BALL_RADIUS := 4.0

var server_url := "ws://localhost:8787/room/pong-1"
var my_role := ""
var connected := false

var ball_pos := Vector2(FIELD_WIDTH * 0.5, FIELD_HEIGHT * 0.5)
var left_y := FIELD_HEIGHT * 0.5
var right_y := FIELD_HEIGHT * 0.5
var score_left := 0
var score_right := 0
var running := false
var winner := ""

var _last_axis := 0.0
var _url_input: LineEdit
var _status_label: Label
var _connect_btn: Button
var _rematch_btn: Button
var _lobby_panel: PanelContainer


func _ready() -> void:
	_build_ui()
	multiplayer.connected_to_server.connect(_on_connected)
	multiplayer.connection_failed.connect(_on_disconnected)
	multiplayer.server_disconnected.connect(_on_disconnected)


func _build_ui() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)

	_lobby_panel = PanelContainer.new()
	_lobby_panel.position = Vector2(140, 120)
	_lobby_panel.custom_minimum_size = Vector2(360, 0)
	layer.add_child(_lobby_panel)

	var vbox := VBoxContainer.new()
	_lobby_panel.add_child(vbox)

	var title := Label.new()
	title.text = "Multiplayer Pong (working-for-godot)"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	vbox.add_child(title)

	_url_input = LineEdit.new()
	_url_input.text = server_url
	vbox.add_child(_url_input)

	_connect_btn = Button.new()
	_connect_btn.text = "Join Room"
	_connect_btn.pressed.connect(_on_connect_pressed)
	vbox.add_child(_connect_btn)

	_status_label = Label.new()
	_status_label.text = "Enter Durable Object WebSocket URL and click Join."
	_status_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	vbox.add_child(_status_label)

	_rematch_btn = Button.new()
	_rematch_btn.text = "Rematch"
	_rematch_btn.visible = false
	_rematch_btn.position = Vector2(270, 220)
	_rematch_btn.custom_minimum_size = Vector2(100, 32)
	_rematch_btn.pressed.connect(func(): request_rematch.rpc_id(1))
	layer.add_child(_rematch_btn)


func _on_connect_pressed() -> void:
	server_url = _url_input.text.strip_edges()
	var peer := WebSocketMultiplayerPeer.new()
	var err := peer.create_client(server_url)
	if err != OK:
		_status_label.text = "Failed to connect (err=%d)" % err
		return
	multiplayer.multiplayer_peer = peer
	_status_label.text = "Connecting..."
	_connect_btn.disabled = true


func _on_connected() -> void:
	connected = true
	_lobby_panel.visible = false
	queue_redraw()


func _on_disconnected() -> void:
	connected = false
	running = false
	my_role = ""
	_lobby_panel.visible = true
	_connect_btn.disabled = false
	_rematch_btn.visible = false
	_status_label.text = "Disconnected."
	multiplayer.multiplayer_peer = null
	queue_redraw()


func _process(_delta: float) -> void:
	if not connected:
		return
	if my_role == "left" or my_role == "right":
		var axis := Input.get_axis(&"move_up", &"move_down")
		if not is_equal_approx(axis, _last_axis) or axis != 0.0:
			_last_axis = axis
			submit_input.rpc_id(1, axis)


func _draw() -> void:
	# Background & center divider
	draw_rect(Rect2(0, 0, FIELD_WIDTH, FIELD_HEIGHT), Color(0.08, 0.1, 0.14))
	for y in range(8, int(FIELD_HEIGHT), 20):
		draw_rect(Rect2(FIELD_WIDTH * 0.5 - 2, y, 4, 10), Color(0.35, 0.4, 0.5))

	# Paddles & ball
	var left_col := Color(0.95, 0.45, 0.65) if my_role == "left" else Color(0.85, 0.9, 0.95)
	var right_col := Color(0.4, 0.85, 0.7) if my_role == "right" else Color(0.85, 0.9, 0.95)
	draw_rect(Rect2(PADDLE_LEFT_X - PADDLE_HALF_W, left_y - PADDLE_HALF_H, PADDLE_HALF_W * 2, PADDLE_HALF_H * 2), left_col)
	draw_rect(Rect2(PADDLE_RIGHT_X - PADDLE_HALF_W, right_y - PADDLE_HALF_H, PADDLE_HALF_W * 2, PADDLE_HALF_H * 2), right_col)
	draw_circle(ball_pos, BALL_RADIUS, Color(1.0, 0.88, 0.35))

	# Scores & status
	var font := ThemeDB.fallback_font
	draw_string(font, Vector2(FIELD_WIDTH * 0.25, 42), str(score_left), HORIZONTAL_ALIGNMENT_CENTER, -1, 28, Color.WHITE)
	draw_string(font, Vector2(FIELD_WIDTH * 0.75, 42), str(score_right), HORIZONTAL_ALIGNMENT_CENTER, -1, 28, Color.WHITE)

	if connected and not running:
		var msg := "Waiting for second player... (You: %s)" % my_role
		if not winner.is_empty():
			msg = "%s Player Wins!" % winner.capitalize()
		draw_string(font, Vector2(0, 190), msg, HORIZONTAL_ALIGNMENT_CENTER, FIELD_WIDTH, 20, Color.WHITE)


@rpc("authority", "call_remote", "reliable")
func assign_role(role: String) -> void:
	my_role = role
	queue_redraw()


@rpc("authority", "call_remote", "unreliable_ordered")
func sync_state(
	bx: float,
	by: float,
	ly: float,
	ry: float,
	sl: int,
	sr: int,
	is_running: bool,
	win: String
) -> void:
	ball_pos = Vector2(bx, by)
	left_y = ly
	right_y = ry
	score_left = sl
	score_right = sr
	running = is_running
	winner = win
	_rematch_btn.visible = connected and not winner.is_empty()
	queue_redraw()


# Server-implemented RPC stubs
@rpc("any_peer", "call_remote", "unreliable_ordered")
func submit_input(_axis: float) -> void:
	pass


@rpc("any_peer", "call_remote", "reliable")
func request_rematch() -> void:
	pass
