extends Node

# Dedicated-server port of Godot's official `networking/multiplayer_pong` demo
# (https://github.com/godotengine/godot-demo-projects/tree/master/networking/multiplayer_pong)
# adapted for Cloudflare Workers Durable Objects (zero 2D physics dependencies).

const FIELD_WIDTH := 640.0
const FIELD_HEIGHT := 400.0
const PADDLE_LEFT_X := 67.0
const PADDLE_RIGHT_X := 573.0
const PADDLE_HALF_W := 4.0
const PADDLE_HALF_H := 16.0
const BALL_RADIUS := 4.0
const DEFAULT_BALL_SPEED := 100.0
const PADDLE_SPEED := 150.0
const SCORE_TO_WIN := 10

var left_peer_id := 0
var right_peer_id := 0
var inputs: Dictionary = {} # peer_id -> float (-1..1)

var left_y := FIELD_HEIGHT * 0.5
var right_y := FIELD_HEIGHT * 0.5
var ball_pos := Vector2(FIELD_WIDTH * 0.5, FIELD_HEIGHT * 0.5)
var ball_dir := Vector2.LEFT
var ball_speed := DEFAULT_BALL_SPEED

var score_left := 0
var score_right := 0
var running := false
var winner := "" # "", "left", or "right"


func _ready() -> void:
	multiplayer.peer_connected.connect(_on_peer_connected)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)


func _on_peer_connected(id: int) -> void:
	inputs[id] = 0.0
	var role := "spectator"
	if left_peer_id == 0:
		left_peer_id = id
		role = "left"
	elif right_peer_id == 0:
		right_peer_id = id
		role = "right"

	assign_role.rpc_id(id, role)

	if left_peer_id != 0 and right_peer_id != 0 and not running and winner.is_empty():
		_start_match()
	else:
		_broadcast_state()


func _on_peer_disconnected(id: int) -> void:
	inputs.erase(id)
	if id == left_peer_id:
		left_peer_id = 0
		running = false
	elif id == right_peer_id:
		right_peer_id = 0
		running = false
	_broadcast_state()


func _start_match() -> void:
	score_left = 0
	score_right = 0
	winner = ""
	left_y = FIELD_HEIGHT * 0.5
	right_y = FIELD_HEIGHT * 0.5
	running = true
	_reset_ball(true)
	_broadcast_state()


func _reset_ball(serve_left: bool) -> void:
	ball_pos = Vector2(FIELD_WIDTH * 0.5, FIELD_HEIGHT * 0.5)
	ball_dir = Vector2.LEFT if serve_left else Vector2.RIGHT
	ball_speed = DEFAULT_BALL_SPEED


func _process(delta: float) -> void:
	if not running:
		return

	# Move paddles (same speed & clamp as official paddle.gd)
	if left_peer_id != 0:
		var axis_l := clampf(float(inputs.get(left_peer_id, 0.0)), -1.0, 1.0)
		left_y = clampf(left_y + axis_l * PADDLE_SPEED * delta, PADDLE_HALF_H, FIELD_HEIGHT - PADDLE_HALF_H)
	if right_peer_id != 0:
		var axis_r := clampf(float(inputs.get(right_peer_id, 0.0)), -1.0, 1.0)
		right_y = clampf(right_y + axis_r * PADDLE_SPEED * delta, PADDLE_HALF_H, FIELD_HEIGHT - PADDLE_HALF_H)

	# Advance ball (same acceleration & wall bounce as official ball.gd)
	ball_speed += delta
	ball_pos += ball_dir * ball_speed * delta

	if (ball_pos.y < BALL_RADIUS and ball_dir.y < 0.0) or (ball_pos.y > FIELD_HEIGHT - BALL_RADIUS and ball_dir.y > 0.0):
		ball_dir.y = -ball_dir.y

	# Pure-math AABB paddle collision replacing Area2D.area_entered
	if ball_dir.x < 0.0 and _hits_paddle(PADDLE_LEFT_X, left_y):
		_bounce(true)
	elif ball_dir.x > 0.0 and _hits_paddle(PADDLE_RIGHT_X, right_y):
		_bounce(false)

	# Scoring
	if ball_pos.x < 0.0:
		score_right += 1
		_check_win_or_serve(false)
	elif ball_pos.x > FIELD_WIDTH:
		score_left += 1
		_check_win_or_serve(true)

	_broadcast_state()


func _hits_paddle(px: float, py: float) -> bool:
	return absf(ball_pos.x - px) <= (PADDLE_HALF_W + BALL_RADIUS) and absf(ball_pos.y - py) <= (PADDLE_HALF_H + BALL_RADIUS)


func _bounce(from_left: bool) -> void:
	ball_dir.x = absf(ball_dir.x) if from_left else -absf(ball_dir.x)
	ball_speed *= 1.1
	ball_dir.y = randf() * 2.0 - 1.0
	ball_dir = ball_dir.normalized()


func _check_win_or_serve(serve_left: bool) -> void:
	if score_left >= SCORE_TO_WIN:
		winner = "left"
		running = false
	elif score_right >= SCORE_TO_WIN:
		winner = "right"
		running = false
	else:
		_reset_ball(serve_left)


func _broadcast_state() -> void:
	sync_state.rpc(
		ball_pos.x,
		ball_pos.y,
		left_y,
		right_y,
		score_left,
		score_right,
		running,
		winner
	)


@rpc("any_peer", "call_remote", "unreliable_ordered")
func submit_input(axis: float) -> void:
	var sender := multiplayer.get_remote_sender_id()
	if sender != 0:
		inputs[sender] = clampf(axis, -1.0, 1.0)


@rpc("any_peer", "call_remote", "reliable")
func request_rematch() -> void:
	if left_peer_id != 0 and right_peer_id != 0 and not running:
		_start_match()


# Client-implemented RPC stubs (names & signatures must match client Main node)
@rpc("authority", "call_remote", "reliable")
func assign_role(_role: String) -> void:
	pass


@rpc("authority", "call_remote", "unreliable_ordered")
func sync_state(
	_bx: float,
	_by: float,
	_ly: float,
	_ry: float,
	_sl: int,
	_sr: int,
	_running: bool,
	_winner: String
) -> void:
	pass
