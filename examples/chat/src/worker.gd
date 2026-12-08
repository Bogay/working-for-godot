extends Object

const WorkersAdapter = preload("res://wfg/adapters/workers_adapter.gd")
const ChatApp = preload("res://app.gd")

var _adapter := WorkersAdapter.new(ChatApp.create_app())


func fetch(request: CFRequest) -> CFResponse:
	return _adapter.fetch(request)
