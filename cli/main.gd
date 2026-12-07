extends Node


func _ready() -> void:
	var code := WorkersCli.dispatch(WorkersCli.collect_cli_args())
	get_tree().quit(code)
