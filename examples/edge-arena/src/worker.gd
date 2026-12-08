extends Object

const WorkersAdapter = preload("res://wfg/adapters/workers_adapter.gd")
const ArenaApp = preload("res://app.gd")

var _adapter := WorkersAdapter.new(ArenaApp.create_app())


func fetch(request: CFRequest) -> CFResponse:
	return _adapter.fetch(request)
