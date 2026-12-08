/**************************************************************************/
/*  workers_main.cpp                                                      */
/**************************************************************************/
/*                         This file is part of:                          */
/*                             GODOT ENGINE                               */
/*                        https://godotengine.org                         */
/**************************************************************************/

#include "os_workers.h"
#include "workers_multiplayer_peer.h"

#define WORKERS_GODOT_INTERNAL_BUILD
#include "godot_workers_gdextension.h"

#include "core/config/engine.h"
#include "core/config/project_settings.h"
#include "core/core_globals.h"
#include "core/extension/gdextension.h"
#include "core/extension/gdextension_manager.h"
#include "core/input/input.h"
#include "core/input/input_map.h"
#include "core/io/file_access_memory.h"
#include "core/io/file_access_pack.h"
#include "core/io/json.h"
#include "core/io/resource_loader.h"
#include "core/math/math_funcs.h"
#include "core/object/class_db.h"
#include "core/object/message_queue.h"
#include "core/object/ref_counted.h"
#include "core/object/script_language.h"
#include "core/os/thread.h"
#include "core/os/thread_safe.h"
#include "core/register_core_types.h"
#include "core/string/translation_server.h"
#include "drivers/register_driver_types.h"
#include "modules/gdscript/gdscript.h"
#include "modules/register_module_types.h"
#include "scene/main/multiplayer_api.h"
#include "scene/main/scene_tree.h"
#include "scene/main/window.h"
#include "scene/register_scene_types.h"
#include "scene/theme/theme_db.h"
#include "servers/audio/audio_driver.h"
#include "servers/audio/audio_driver_dummy.h"
#include "servers/audio/audio_server.h"
#include "servers/camera/camera_server.h"
#include "servers/display/accessibility_server.h"
#include "servers/display/display_server.h"
#include "servers/display/display_server_headless.h"
#include "servers/register_server_types.h"
#include "servers/rendering/rendering_server_default.h"
#include "servers/text/text_server.h"
#include "servers/text/text_server_dummy.h"

#include <emscripten/emscripten.h>

#include <cstdint>
#include <cstdlib>
#include <cstring>

class CFRequest : public RefCounted {
	GDCLASS(CFRequest, RefCounted);

	String method;
	String url;
	String body;
	Dictionary headers;

protected:
	static void _bind_methods() {
		ClassDB::bind_method(D_METHOD("get_method"), &CFRequest::get_method);
		ClassDB::bind_method(D_METHOD("get_url"), &CFRequest::get_url);
		ClassDB::bind_method(D_METHOD("get_body"), &CFRequest::get_body);
		ClassDB::bind_method(D_METHOD("get_headers"), &CFRequest::get_headers);
		ClassDB::bind_method(D_METHOD("get_header", "name", "default_value"), &CFRequest::get_header, DEFVAL(String()));

		ADD_PROPERTY(PropertyInfo(Variant::STRING, "method"), "", "get_method");
		ADD_PROPERTY(PropertyInfo(Variant::STRING, "url"), "", "get_url");
		ADD_PROPERTY(PropertyInfo(Variant::STRING, "body"), "", "get_body");
		ADD_PROPERTY(PropertyInfo(Variant::DICTIONARY, "headers"), "", "get_headers");
	}

public:
	void setup(const String &p_method, const String &p_url, const String &p_body, const Dictionary &p_headers = Dictionary()) {
		method = p_method;
		url = p_url;
		body = p_body;
		headers = p_headers;
	}

	String get_method() const { return method; }
	String get_url() const { return url; }
	String get_body() const { return body; }
	Dictionary get_headers() const { return headers; }
	String get_header(const String &p_name, const String &p_default = String()) const {
		String key = p_name.to_lower();
		if (headers.has(key)) {
			return String(headers[key]);
		}
		if (headers.has(p_name)) {
			return String(headers[p_name]);
		}
		return p_default;
	}
};

class CFResponse : public RefCounted {
	GDCLASS(CFResponse, RefCounted);

	int status = 200;
	String body;
	Dictionary headers;

protected:
	static void _bind_methods() {
		ClassDB::bind_static_method("CFResponse", D_METHOD("text", "body", "status"), &CFResponse::text, DEFVAL(200));
		ClassDB::bind_static_method("CFResponse", D_METHOD("json", "data", "status"), &CFResponse::json, DEFVAL(200));

		ClassDB::bind_method(D_METHOD("get_status"), &CFResponse::get_status);
		ClassDB::bind_method(D_METHOD("set_status", "status"), &CFResponse::set_status);
		ClassDB::bind_method(D_METHOD("get_body"), &CFResponse::get_body);
		ClassDB::bind_method(D_METHOD("set_body", "body"), &CFResponse::set_body);
		ClassDB::bind_method(D_METHOD("get_headers"), &CFResponse::get_headers);
		ClassDB::bind_method(D_METHOD("set_header", "name", "value"), &CFResponse::set_header);

		ADD_PROPERTY(PropertyInfo(Variant::INT, "status"), "set_status", "get_status");
		ADD_PROPERTY(PropertyInfo(Variant::STRING, "body"), "set_body", "get_body");
	}

public:
	static Ref<CFResponse> text(const String &p_body, int p_status = 200) {
		Ref<CFResponse> res;
		res.instantiate();
		res->status = p_status;
		res->body = p_body;
		res->headers["content-type"] = "text/plain; charset=utf-8";
		return res;
	}

	static Ref<CFResponse> json(const Variant &p_data, int p_status = 200) {
		Ref<CFResponse> res;
		res.instantiate();
		res->status = p_status;
		res->body = JSON::stringify(p_data);
		res->headers["content-type"] = "application/json; charset=utf-8";
		return res;
	}

	int get_status() const { return status; }
	void set_status(int p_status) { status = p_status; }
	String get_body() const { return body; }
	void set_body(const String &p_body) { body = p_body; }
	Dictionary get_headers() const { return headers; }
	void set_header(const String &p_name, const String &p_value) { headers[p_name] = p_value; }
};

// ---------------------------------------------------------------------------
// Native Cloudflare Bindings Bridge (Sync DO SQLite/Env + Async CFPromise)
// ---------------------------------------------------------------------------

EM_JS(char *, js_workers_sync_host_call, (const char *req_ptr), {
	const toCString = (str) => {
		const len = lengthBytesUTF8(str) + 1;
		const out = _malloc(len);
		stringToUTF8(str, out, len);
		return out;
	};
	if (typeof Module.onSyncHostCall !== "function") {
		return toCString(JSON.stringify({ ok: false, error: "Sync host bridge not registered" }));
	}
	try {
		const res = Module.onSyncHostCall(UTF8ToString(req_ptr));
		return toCString(typeof res === "string" ? res : JSON.stringify(res));
	} catch (err) {
		return toCString(JSON.stringify({ ok: false, error: String(err && err.message ? err.message : err) }));
	}
});

class CFPromise : public RefCounted {
	GDCLASS(CFPromise, RefCounted);

	bool done = false;
	bool ok = false;
	Variant value;
	String error_msg;

protected:
	static void _bind_methods() {
		ClassDB::bind_method(D_METHOD("is_done"), &CFPromise::is_done);
		ClassDB::bind_method(D_METHOD("is_ok"), &CFPromise::is_ok);
		ClassDB::bind_method(D_METHOD("get_value"), &CFPromise::get_value);
		ClassDB::bind_method(D_METHOD("get_error"), &CFPromise::get_error);

		ADD_SIGNAL(MethodInfo("completed", PropertyInfo(Variant::NIL, "result")));
		ADD_SIGNAL(MethodInfo("failed", PropertyInfo(Variant::STRING, "error")));
	}

public:
	bool is_done() const { return done; }
	bool is_ok() const { return ok; }
	Variant get_value() const { return value; }
	String get_error() const { return error_msg; }

	void _resolve(bool p_ok, const Variant &p_val, const String &p_err) {
		if (done) {
			return;
		}
		done = true;
		ok = p_ok;
		value = p_val;
		error_msg = p_err;
		if (!p_ok) {
			emit_signal("failed", error_msg);
		}
		emit_signal("completed", value);
	}
};

struct ActorContext {
	int32_t id = 0;
	Node *container = nullptr;
	Node *main_node = nullptr;
	NodePath root_path;
	Ref<MultiplayerAPI> multiplayer;
	Ref<WorkersMultiplayerPeer> mp_peer;
	Vector<String> outgoing_host_calls;
};

static int32_t next_host_call_id = 1;
static HashMap<int32_t, Ref<CFPromise>> pending_host_promises;
static HashMap<int32_t, int32_t> pending_host_promise_actor;
static Vector<String> outgoing_host_calls;

static int32_t next_actor_id = 1;
static int32_t current_actor_id = 0;
static HashMap<int32_t, ActorContext> actors;
static HashMap<String, Ref<Script>> compiled_script_cache;

static Ref<CFPromise> queue_async_host_call(const String &p_op, const Dictionary &p_args) {
	Ref<CFPromise> promise;
	promise.instantiate();

	int32_t call_id = next_host_call_id++;
	pending_host_promises[call_id] = promise;
	pending_host_promise_actor[call_id] = current_actor_id;

	Dictionary payload;
	payload["id"] = call_id;
	payload["op"] = p_op;
	payload["args"] = p_args;
	String serialized = JSON::stringify(payload);
	if (current_actor_id > 0 && actors.has(current_actor_id)) {
		actors[current_actor_id].outgoing_host_calls.push_back(serialized);
	} else {
		outgoing_host_calls.push_back(serialized);
	}
	return promise;
}

static Dictionary invoke_sync_host_call(const String &p_op, const Dictionary &p_args) {
	Dictionary payload;
	payload["op"] = p_op;
	payload["args"] = p_args;

	CharString utf8 = JSON::stringify(payload).utf8();
	char *raw = js_workers_sync_host_call(utf8.get_data());
	String response_str;
	if (raw) {
		response_str = String::utf8(raw);
		std::free(raw);
	}

	Variant parsed = JSON::parse_string(response_str);
	if (parsed.get_type() == Variant::DICTIONARY) {
		return parsed;
	}
	Dictionary err_dict;
	err_dict["ok"] = false;
	err_dict["error"] = "Invalid JSON from sync host bridge";
	return err_dict;
}

class CFStorage : public Object {
	GDCLASS(CFStorage, Object);

protected:
	static void _bind_methods() {
		ClassDB::bind_static_method("CFStorage", D_METHOD("sql", "query", "params"), &CFStorage::sql, DEFVAL(Array()));
		ClassDB::bind_static_method("CFStorage", D_METHOD("get_value", "key"), &CFStorage::get_value);
		ClassDB::bind_static_method("CFStorage", D_METHOD("put_value", "key", "value"), &CFStorage::put_value);
		ClassDB::bind_static_method("CFStorage", D_METHOD("delete_value", "key"), &CFStorage::delete_value);
		ClassDB::bind_static_method("CFStorage", D_METHOD("set_alarm", "delay_ms"), &CFStorage::set_alarm);
	}

public:
	static Array sql(const String &p_query, const Array &p_params = Array()) {
		Dictionary args;
		args["query"] = p_query;
		args["params"] = p_params;
		Dictionary res = invoke_sync_host_call("storage.sql", args);
		if (!bool(res.get("ok", false))) {
			print_error(vformat("CFStorage.sql error: %s", String(res.get("error", "unknown"))));
			return Array();
		}
		Variant rows = res.get("value", Array());
		return rows.get_type() == Variant::ARRAY ? Array(rows) : Array();
	}

	static Ref<CFPromise> get_value(const String &p_key) {
		Dictionary args;
		args["key"] = p_key;
		return queue_async_host_call("storage.get", args);
	}

	static Ref<CFPromise> put_value(const String &p_key, const Variant &p_value) {
		Dictionary args;
		args["key"] = p_key;
		args["value"] = p_value;
		return queue_async_host_call("storage.put", args);
	}

	static Ref<CFPromise> delete_value(const String &p_key) {
		Dictionary args;
		args["key"] = p_key;
		return queue_async_host_call("storage.delete", args);
	}

	static Ref<CFPromise> set_alarm(int64_t p_delay_ms) {
		Dictionary args;
		args["delay_ms"] = p_delay_ms;
		return queue_async_host_call("storage.setAlarm", args);
	}
};

class CFEnv : public Object {
	GDCLASS(CFEnv, Object);

protected:
	static void _bind_methods() {
		ClassDB::bind_static_method("CFEnv", D_METHOD("get_var", "name", "default_value"), &CFEnv::get_var, DEFVAL(String()));
		ClassDB::bind_static_method("CFEnv", D_METHOD("kv_get", "binding", "key"), &CFEnv::kv_get);
		ClassDB::bind_static_method("CFEnv", D_METHOD("kv_put", "binding", "key", "value"), &CFEnv::kv_put);
		ClassDB::bind_static_method("CFEnv", D_METHOD("kv_delete", "binding", "key"), &CFEnv::kv_delete);
		ClassDB::bind_static_method("CFEnv", D_METHOD("d1_all", "binding", "sql", "params"), &CFEnv::d1_all, DEFVAL(Array()));
		ClassDB::bind_static_method("CFEnv", D_METHOD("d1_first", "binding", "sql", "params"), &CFEnv::d1_first, DEFVAL(Array()));
		ClassDB::bind_static_method("CFEnv", D_METHOD("d1_run", "binding", "sql", "params"), &CFEnv::d1_run, DEFVAL(Array()));
		ClassDB::bind_static_method("CFEnv", D_METHOD("do_fetch", "binding", "name", "path", "method", "body"), &CFEnv::do_fetch, DEFVAL(String("GET")), DEFVAL(String()));
		ClassDB::bind_static_method("CFEnv", D_METHOD("fetch", "url", "method", "body", "headers"), &CFEnv::fetch, DEFVAL(String("GET")), DEFVAL(String()), DEFVAL(Dictionary()));
		ClassDB::bind_static_method("CFEnv", D_METHOD("call_async", "op", "args"), &CFEnv::call_async, DEFVAL(Dictionary()));
		ClassDB::bind_static_method("CFEnv", D_METHOD("call_sync", "op", "args"), &CFEnv::call_sync, DEFVAL(Dictionary()));
	}

public:
	static String get_var(const String &p_name, const String &p_default = String()) {
		Dictionary args;
		args["name"] = p_name;
		Dictionary res = invoke_sync_host_call("env.var", args);
		if (!bool(res.get("ok", false)) || res.get("value", Variant()).get_type() == Variant::NIL) {
			return p_default;
		}
		return String(res.get("value", p_default));
	}

	static Ref<CFPromise> kv_get(const String &p_binding, const String &p_key) {
		Dictionary args;
		args["binding"] = p_binding;
		args["key"] = p_key;
		return queue_async_host_call("kv.get", args);
	}

	static Ref<CFPromise> kv_put(const String &p_binding, const String &p_key, const String &p_value) {
		Dictionary args;
		args["binding"] = p_binding;
		args["key"] = p_key;
		args["value"] = p_value;
		return queue_async_host_call("kv.put", args);
	}

	static Ref<CFPromise> kv_delete(const String &p_binding, const String &p_key) {
		Dictionary args;
		args["binding"] = p_binding;
		args["key"] = p_key;
		return queue_async_host_call("kv.delete", args);
	}

	static Ref<CFPromise> d1_all(const String &p_binding, const String &p_sql, const Array &p_params = Array()) {
		Dictionary args;
		args["binding"] = p_binding;
		args["sql"] = p_sql;
		args["params"] = p_params;
		return queue_async_host_call("d1.all", args);
	}

	static Ref<CFPromise> d1_first(const String &p_binding, const String &p_sql, const Array &p_params = Array()) {
		Dictionary args;
		args["binding"] = p_binding;
		args["sql"] = p_sql;
		args["params"] = p_params;
		return queue_async_host_call("d1.first", args);
	}

	static Ref<CFPromise> d1_run(const String &p_binding, const String &p_sql, const Array &p_params = Array()) {
		Dictionary args;
		args["binding"] = p_binding;
		args["sql"] = p_sql;
		args["params"] = p_params;
		return queue_async_host_call("d1.run", args);
	}

	static Ref<CFPromise> do_fetch(const String &p_binding, const String &p_name, const String &p_path, const String &p_method = "GET", const String &p_body = "") {
		Dictionary args;
		args["binding"] = p_binding;
		args["name"] = p_name;
		args["path"] = p_path;
		args["method"] = p_method;
		args["body"] = p_body;
		return queue_async_host_call("do.fetch", args);
	}

	static Ref<CFPromise> fetch(const String &p_url, const String &p_method = "GET", const String &p_body = "", const Dictionary &p_headers = Dictionary()) {
		Dictionary args;
		args["url"] = p_url;
		args["method"] = p_method;
		args["body"] = p_body;
		args["headers"] = p_headers;
		return queue_async_host_call("fetch", args);
	}

	static Ref<CFPromise> call_async(const String &p_op, const Dictionary &p_args = Dictionary()) {
		return queue_async_host_call(p_op, p_args);
	}

	static Variant call_sync(const String &p_op, const Dictionary &p_args = Dictionary()) {
		Dictionary res = invoke_sync_host_call(p_op, p_args);
		if (!bool(res.get("ok", false))) {
			print_error(vformat("CFEnv.call_sync(%s) error: %s", p_op, String(res.get("error", "unknown"))));
			return Variant();
		}
		return res.get("value", Variant());
	}
};

static OS_Workers *os = nullptr;
static Engine *engine = nullptr;
static PackedData *packed_data = nullptr;
static ProjectSettings *project_settings = nullptr;
static InputMap *input_map = nullptr;
static TranslationServer *translation_server = nullptr;
static TextServerManager *tsman = nullptr;
static MessageQueue *message_queue = nullptr;
static Input *input = nullptr;
static AccessibilityServer *accessibility_server = nullptr;
static DisplayServer *display_server = nullptr;
static RenderingServer *rendering_server = nullptr;
static AudioServer *audio_server = nullptr;
static CameraServer *camera_server = nullptr;
static ThemeDB *theme_db = nullptr;
static SceneTree *scene_tree = nullptr;
static Ref<WorkersMultiplayerPeer> mp_peer;
static Ref<GDScript> worker_script;
static Object *worker_instance = nullptr;
static bool initialized = false;

static char *alloc_c_str(const String &p_str) {
	CharString utf8 = p_str.utf8();
	size_t len = utf8.length();
	char *out = static_cast<char *>(std::malloc(len + 1));
	if (out) {
		std::memcpy(out, utf8.get_data(), len);
		out[len] = '\0';
	}
	return out;
}

extern "C" {

__attribute__((weak)) void godot_workers_register_static_gdextensions(void);

int godot_workers_add_static_gdextension(const char *p_name, GDExtensionInitializationFunction p_init_func) {
	if (!p_name || !p_init_func) {
		return -1;
	}
	GDExtensionManager *mgr = GDExtensionManager::get_singleton();
	if (!mgr) {
		return -2;
	}
	String path = String::utf8(p_name);
	if (!path.begins_with("libgodot://")) {
		path = "libgodot://" + path;
	}
	GDExtensionManager::LoadStatus status = mgr->load_extension_from_function(
			path, GDExtensionPtr<const GDExtensionInitializationFunction>(&p_init_func));
	if (status != GDExtensionManager::LOAD_STATUS_OK && status != GDExtensionManager::LOAD_STATUS_ALREADY_LOADED) {
		print_error(vformat("Failed to register static GDExtension '%s' (status=%d)", path, (int)status));
		return static_cast<int>(status);
	}
	return 0;
}

EMSCRIPTEN_KEEPALIVE int godot_workers_init() {
	if (initialized) {
		return 0;
	}

	Thread::make_main_thread();
	os = new OS_Workers();
	os->initialize();
	CoreGlobals::print_ready = true;

	engine = memnew(Engine);
	packed_data = memnew(PackedData);
	register_core_types();
	register_core_driver_types();

	project_settings = memnew(ProjectSettings);
	register_core_settings();

	static const char empty_class_cache[] = "list=[]\n";
	Vector<uint8_t> cache_bytes;
	cache_bytes.resize(sizeof(empty_class_cache) - 1);
	std::memcpy(cache_bytes.ptrw(), empty_class_cache, cache_bytes.size());
	FileAccessMemory::register_file(project_settings->get_global_class_list_path(), cache_bytes);

	input_map = memnew(InputMap);
	input_map->load_default();
	translation_server = memnew(TranslationServer);
	tsman = memnew(TextServerManager);

	register_early_core_singletons();
	initialize_modules(MODULE_INITIALIZATION_LEVEL_CORE);
	GDExtension::initialize_gdextensions();
	if (godot_workers_register_static_gdextensions) {
		godot_workers_register_static_gdextensions();
	}
	GDExtensionManager::get_singleton()->initialize_extensions(GDExtension::INITIALIZATION_LEVEL_CORE);
	register_core_singletons();

	message_queue = memnew(MessageQueue);
	register_server_types();
	initialize_modules(MODULE_INITIALIZATION_LEVEL_SERVERS);
	GDExtensionManager::get_singleton()->initialize_extensions(GDExtension::INITIALIZATION_LEVEL_SERVERS);

	Ref<TextServerDummy> ts_dummy;
	ts_dummy.instantiate();
	tsman->add_interface(ts_dummy);
	tsman->set_primary_interface(ts_dummy);

	input = memnew(Input);

	if (AccessibilityServer::get_create_function_count() > 0) {
		Error aerr = OK;
		accessibility_server = AccessibilityServer::create(0, aerr);
		if (accessibility_server) {
			accessibility_server->set_mode(AccessibilityServerEnums::ACCESSIBILITY_DISABLED);
		}
	}

	Error derr = OK;
	display_server = DisplayServer::create(
			0,
			"dummy",
			DisplayServerEnums::WINDOW_MODE_WINDOWED,
			DisplayServerEnums::VSYNC_DISABLED,
			0,
			nullptr,
			Size2i(64, 64),
			0,
			DisplayServerEnums::CONTEXT_ENGINE,
			0,
			derr);
	if (!display_server || derr != OK) {
		return -10;
	}

	rendering_server = memnew(RenderingServerDefault(false));
	rendering_server->init();
	rendering_server->set_render_loop_enabled(false);

	if (AudioDriverDummy::get_dummy_singleton()) {
		AudioDriverDummy::get_dummy_singleton()->set_use_threads(false);
		AudioDriverDummy::get_dummy_singleton()->set_mix_rate(44100);
	}
	if (AudioDriverManager::get_driver_count() > 0) {
		AudioDriverManager::initialize(AudioDriverManager::get_driver_count() - 1);
	}
	audio_server = memnew(AudioServer);
	audio_server->init();

	camera_server = CameraServer::create();

	register_driver_types();
	theme_db = memnew(ThemeDB);
	register_scene_types();
	initialize_modules(MODULE_INITIALIZATION_LEVEL_SCENE);

	GDREGISTER_CLASS(CFRequest);
	GDREGISTER_CLASS(CFResponse);
	GDREGISTER_CLASS(CFPromise);
	GDREGISTER_CLASS(CFStorage);
	GDREGISTER_CLASS(CFEnv);
	GDREGISTER_CLASS(WorkersMultiplayerPeer);

	GDExtensionManager::get_singleton()->initialize_extensions(GDExtension::INITIALIZATION_LEVEL_SCENE);

	register_server_singletons();
	register_scene_singletons();
	theme_db->initialize_theme_noproject();

	ScriptServer::init_languages();
	set_current_thread_safe_for_nodes(true);

	scene_tree = memnew(SceneTree);
	os->set_main_loop(scene_tree);
	scene_tree->initialize();
	GDExtensionManager::get_singleton()->startup();

	initialized = true;
	return 0;
}

EMSCRIPTEN_KEEPALIVE int godot_workers_reseed_rng() {
	if (!initialized) {
		return -1;
	}
	Math::randomize();
	return 0;
}

EMSCRIPTEN_KEEPALIVE int godot_workers_load_gdscript(const char *p_source) {
	if (!initialized || !p_source) {
		return -1;
	}

	worker_script.instantiate();
	worker_script->set_path("res://worker.gd");
	worker_script->set_source_code(String::utf8(p_source));
	Error err = worker_script->reload();
	if (err != OK) {
		return static_cast<int>(err);
	}

	Object *obj = ClassDB::instantiate(worker_script->get_instance_base_type());
	if (!obj) {
		return -2;
	}
	if (RefCounted *rc = Object::cast_to<RefCounted>(obj)) {
		rc->init_ref();
	}
	obj->set_script(worker_script);

	worker_instance = obj;
	return 0;
}

EMSCRIPTEN_KEEPALIVE char *godot_workers_call_fetch_ex(const char *p_method, const char *p_url, const char *p_body, const char *p_headers_json) {
	Dictionary out;
	if (!initialized || !worker_instance) {
		out["status"] = 500;
		out["body"] = "Worker script not loaded";
		return alloc_c_str(JSON::stringify(out));
	}

	Dictionary req_headers;
	if (p_headers_json && p_headers_json[0] != '\0') {
		Variant parsed = JSON::parse_string(String::utf8(p_headers_json));
		if (parsed.get_type() == Variant::DICTIONARY) {
			req_headers = parsed;
		}
	}

	Ref<CFRequest> req;
	req.instantiate();
	req->setup(
			p_method ? String::utf8(p_method) : String("GET"),
			p_url ? String::utf8(p_url) : String("/"),
			p_body ? String::utf8(p_body) : String(""),
			req_headers);

	Variant arg = req;
	const Variant *args[1] = { &arg };
	Callable::CallError ce;
	Variant ret = worker_instance->callp("fetch", args, 1, ce);
	if (ce.error != Callable::CallError::CALL_OK) {
		print_error(vformat("fetch callp error: %d (arg=%d, expected=%d)", (int)ce.error, ce.argument, ce.expected));
	}
	Ref<CFResponse> res = ret;
	if (res.is_valid()) {
		out["status"] = res->get_status();
		out["headers"] = res->get_headers();
		out["body"] = res->get_body();
	} else {
		out["status"] = 200;
		out["headers"] = Dictionary();
		out["body"] = ret.stringify();
	}

	return alloc_c_str(JSON::stringify(out));
}

EMSCRIPTEN_KEEPALIVE char *godot_workers_call_fetch(const char *p_method, const char *p_url, const char *p_body) {
	return godot_workers_call_fetch_ex(p_method, p_url, p_body, "{}");
}

EMSCRIPTEN_KEEPALIVE void godot_workers_free_str(char *p_ptr) {
	std::free(p_ptr);
}

EMSCRIPTEN_KEEPALIVE int godot_workers_mount_file(const char *p_path, const uint8_t *p_data, int32_t p_len) {
	if (!initialized || !p_path || p_len < 0 || (p_len > 0 && !p_data)) {
		return -1;
	}

	Vector<uint8_t> data;
	data.resize(p_len);
	if (p_len > 0) {
		std::memcpy(data.ptrw(), p_data, static_cast<size_t>(p_len));
	}

	FileAccessMemory::register_file(String::utf8(p_path), data);
	compiled_script_cache.erase(String::utf8(p_path));
	return 0;
}

static Error load_or_get_cached_script(const String &p_res_path, Ref<Script> &r_script) {
	if (compiled_script_cache.has(p_res_path)) {
		r_script = compiled_script_cache[p_res_path];
		return OK;
	}
	Error err = OK;
	Ref<Script> script;
	if (p_res_path.ends_with(".gd")) {
		String src = FileAccess::get_file_as_string(p_res_path, &err);
		if (err != OK) {
			return err;
		}
		Ref<GDScript> gdscript;
		gdscript.instantiate();
		gdscript->set_path(p_res_path);
		gdscript->set_source_code(src);
		err = gdscript->reload();
		if (err != OK) {
			return err;
		}
		script = gdscript;
	} else {
		Ref<Resource> res = ResourceLoader::load(p_res_path, "", ResourceLoader::CACHE_MODE_REUSE, &err);
		if (err != OK) {
			return err;
		}
		script = res;
	}
	if (script.is_null() || !script->can_instantiate()) {
		return ERR_CANT_CREATE;
	}
	compiled_script_cache[p_res_path] = script;
	r_script = script;
	return OK;
}

EMSCRIPTEN_KEEPALIVE int godot_workers_precompile_script(const char *p_res_path) {
	if (!initialized || !p_res_path) {
		return -1;
	}
	Ref<Script> script;
	Error err = load_or_get_cached_script(String::utf8(p_res_path), script);
	return err == OK ? 0 : static_cast<int>(err);
}

EMSCRIPTEN_KEEPALIVE int godot_workers_load_node_script(const char *p_res_path, const char *p_node_name) {
	if (!initialized || !scene_tree || !p_res_path || !p_node_name) {
		return -1;
	}

	String res_path = String::utf8(p_res_path);
	String node_name = String::utf8(p_node_name);
	Window *root = scene_tree->get_root();
	if (!root) {
		return -2;
	}
	if (root->has_node(NodePath(node_name))) {
		return -3;
	}

	Ref<Script> script;
	Error err = load_or_get_cached_script(res_path, script);
	if (err != OK || script.is_null()) {
		return err != OK ? static_cast<int>(err) : -4;
	}

	StringName base_type = script->get_instance_base_type();
	Object *obj = ClassDB::instantiate(base_type);
	Node *node = Object::cast_to<Node>(obj);
	if (!node) {
		if (obj) {
			memdelete(obj);
		}
		return -5;
	}

	node->set_name(node_name);
	node->set_script(script);
	root->add_child(node);
	return 0;
}

EMSCRIPTEN_KEEPALIVE int godot_workers_mp_start_server() {
	if (!initialized || !scene_tree) {
		return -1;
	}

	Ref<MultiplayerAPI> mp = scene_tree->get_multiplayer();
	if (mp.is_null()) {
		return -2;
	}

	mp_peer.instantiate();
	mp_peer->start_server();
	mp->set_multiplayer_peer(mp_peer);
	return 0;
}

EMSCRIPTEN_KEEPALIVE int godot_workers_peer_connect(int32_t p_peer_id) {
	if (mp_peer.is_null()) {
		return -1;
	}
	mp_peer->push_peer_connect(p_peer_id);
	return 0;
}

EMSCRIPTEN_KEEPALIVE int godot_workers_peer_disconnect(int32_t p_peer_id) {
	if (mp_peer.is_null()) {
		return -1;
	}
	mp_peer->push_peer_disconnect(p_peer_id);
	return 0;
}

EMSCRIPTEN_KEEPALIVE int godot_workers_peer_packet(int32_t p_peer_id, const uint8_t *p_data, int32_t p_len) {
	if (mp_peer.is_null() || p_len < 0 || (p_len > 0 && !p_data)) {
		return -1;
	}
	mp_peer->push_packet(p_peer_id, p_data, p_len);
	return 0;
}

EMSCRIPTEN_KEEPALIVE int godot_workers_step(double p_delta) {
	if (!initialized || !scene_tree) {
		return -1;
	}
	GDExtensionManager::get_singleton()->frame();
	bool quit = scene_tree->process(p_delta);
	return quit ? 1 : 0;
}

EMSCRIPTEN_KEEPALIVE int godot_workers_pop_event(int32_t *r_kind, int32_t *r_peer_id, uint32_t *r_ptr, int32_t *r_len) {
	if (mp_peer.is_null() || !r_kind || !r_peer_id || !r_ptr || !r_len) {
		return 0;
	}
	int32_t kind = 0;
	int32_t peer_id = 0;
	const uint8_t *ptr = nullptr;
	int32_t len = 0;
	if (!mp_peer->pop_outgoing_event(kind, peer_id, ptr, len)) {
		return 0;
	}
	*r_kind = kind;
	*r_peer_id = peer_id;
	*r_ptr = static_cast<uint32_t>(reinterpret_cast<uintptr_t>(ptr));
	*r_len = len;
	return 1;
}

EMSCRIPTEN_KEEPALIVE char *godot_workers_call_node(const char *p_node_path, const char *p_method, const char *p_arg_json) {
	if (!initialized || !scene_tree || !p_node_path || !p_method) {
		return alloc_c_str("null");
	}
	Window *root = scene_tree->get_root();
	if (!root) {
		return alloc_c_str("null");
	}
	Node *node = root->get_node_or_null(NodePath(String::utf8(p_node_path)));
	if (!node) {
		return alloc_c_str("null");
	}

	Callable::CallError ce;
	Variant ret;
	if (p_arg_json && p_arg_json[0] != '\0') {
		Variant arg = String::utf8(p_arg_json);
		const Variant *args[1] = { &arg };
		ret = node->callp(StringName(String::utf8(p_method)), args, 1, ce);
	} else {
		ret = node->callp(StringName(String::utf8(p_method)), nullptr, 0, ce);
	}

	if (ce.error != Callable::CallError::CALL_OK) {
		print_error(vformat("call_node %s.%s callp error: %d (arg=%d, expected=%d)",
				String::utf8(p_node_path), String::utf8(p_method), (int)ce.error, ce.argument, ce.expected));
		return alloc_c_str("null");
	}

	return alloc_c_str(ret.get_type() == Variant::STRING ? String(ret) : JSON::stringify(ret));
}

EMSCRIPTEN_KEEPALIVE char *godot_workers_pop_host_call() {
	if (outgoing_host_calls.is_empty()) {
		return nullptr;
	}
	String next = outgoing_host_calls[0];
	outgoing_host_calls.remove_at(0);
	return alloc_c_str(next);
}

EMSCRIPTEN_KEEPALIVE int godot_workers_resolve_host_call(int32_t p_id, int32_t p_ok, const char *p_json) {
	if (!pending_host_promises.has(p_id)) {
		return -1;
	}
	Ref<CFPromise> promise = pending_host_promises[p_id];
	int32_t prev_actor = current_actor_id;
	if (pending_host_promise_actor.has(p_id)) {
		current_actor_id = pending_host_promise_actor[p_id];
		pending_host_promise_actor.erase(p_id);
	}
	pending_host_promises.erase(p_id);

	String json_str = p_json ? String::utf8(p_json) : String("null");
	if (p_ok != 0) {
		Variant val = JSON::parse_string(json_str);
		promise->_resolve(true, val, String());
	} else {
		promise->_resolve(false, Variant(), json_str);
	}
	current_actor_id = prev_actor;
	return 0;
}

// ---------------------------------------------------------------------------
// Multi-Actor C ABI (shared pre-warmed WASM isolate hosting multiple DOs)
// ---------------------------------------------------------------------------

EMSCRIPTEN_KEEPALIVE int32_t godot_workers_actor_create(const char *p_res_path, const char *p_node_name) {
	if (!initialized || !scene_tree || !p_res_path || !p_node_name) {
		return -1;
	}
	Window *root = scene_tree->get_root();
	if (!root) {
		return -2;
	}

	Ref<Script> script;
	Error err = load_or_get_cached_script(String::utf8(p_res_path), script);
	if (err != OK || script.is_null()) {
		return err != OK ? -static_cast<int32_t>(err) - 100 : -4;
	}

	StringName base_type = script->get_instance_base_type();
	Object *obj = ClassDB::instantiate(base_type);
	Node *main_node = Object::cast_to<Node>(obj);
	if (!main_node) {
		if (obj) {
			memdelete(obj);
		}
		return -5;
	}

	int32_t actor_id = next_actor_id++;
	Node *container = memnew(Node);
	container->set_name(vformat("__wfg_actor_%d", actor_id));
	container->set_process_mode(Node::PROCESS_MODE_INHERIT);
	root->add_child(container);

	NodePath actor_root_path = container->get_path();
	Ref<MultiplayerAPI> mp = MultiplayerAPI::create_default_interface();
	Ref<WorkersMultiplayerPeer> peer;
	peer.instantiate();
	peer->start_server();
	mp->set_multiplayer_peer(peer);
	scene_tree->set_multiplayer(mp, actor_root_path);

	ActorContext ctx;
	ctx.id = actor_id;
	ctx.container = container;
	ctx.main_node = main_node;
	ctx.root_path = actor_root_path;
	ctx.multiplayer = mp;
	ctx.mp_peer = peer;
	actors[actor_id] = ctx;

	int32_t prev_actor = current_actor_id;
	current_actor_id = actor_id;
	main_node->set_name(String::utf8(p_node_name));
	main_node->set_script(script);
	container->add_child(main_node);
	current_actor_id = prev_actor;

	return actor_id;
}

EMSCRIPTEN_KEEPALIVE int godot_workers_actor_destroy(int32_t p_actor_id) {
	if (!actors.has(p_actor_id)) {
		return -1;
	}
	ActorContext ctx = actors[p_actor_id];
	actors.erase(p_actor_id);

	if (scene_tree && !ctx.root_path.is_empty()) {
		scene_tree->set_multiplayer(Ref<MultiplayerAPI>(), ctx.root_path);
	}
	if (ctx.container) {
		if (ctx.container->get_parent()) {
			ctx.container->get_parent()->remove_child(ctx.container);
		}
		memdelete(ctx.container);
	}
	return 0;
}

EMSCRIPTEN_KEEPALIVE int godot_workers_actor_peer_connect(int32_t p_actor_id, int32_t p_peer_id) {
	if (!actors.has(p_actor_id) || actors[p_actor_id].mp_peer.is_null()) {
		return -1;
	}
	actors[p_actor_id].mp_peer->push_peer_connect(p_peer_id);
	return 0;
}

EMSCRIPTEN_KEEPALIVE int godot_workers_actor_peer_disconnect(int32_t p_actor_id, int32_t p_peer_id) {
	if (!actors.has(p_actor_id) || actors[p_actor_id].mp_peer.is_null()) {
		return -1;
	}
	actors[p_actor_id].mp_peer->push_peer_disconnect(p_peer_id);
	return 0;
}

EMSCRIPTEN_KEEPALIVE int godot_workers_actor_peer_packet(int32_t p_actor_id, int32_t p_peer_id, const uint8_t *p_data, int32_t p_len) {
	if (!actors.has(p_actor_id) || actors[p_actor_id].mp_peer.is_null() || p_len < 0 || (p_len > 0 && !p_data)) {
		return -1;
	}
	actors[p_actor_id].mp_peer->push_packet(p_peer_id, p_data, p_len);
	return 0;
}

EMSCRIPTEN_KEEPALIVE int godot_workers_actor_step(int32_t p_actor_id, double p_delta) {
	if (!initialized || !scene_tree || !actors.has(p_actor_id)) {
		return -1;
	}

	// Pause sibling actors so only this actor's subtree processes during this step.
	for (KeyValue<int32_t, ActorContext> &E : actors) {
		if (E.value.container) {
			E.value.container->set_process_mode(
					E.key == p_actor_id ? Node::PROCESS_MODE_INHERIT : Node::PROCESS_MODE_DISABLED);
		}
	}

	int32_t prev_actor = current_actor_id;
	current_actor_id = p_actor_id;
	GDExtensionManager::get_singleton()->frame();
	bool quit = scene_tree->process(p_delta);
	current_actor_id = prev_actor;

	for (KeyValue<int32_t, ActorContext> &E : actors) {
		if (E.value.container) {
			E.value.container->set_process_mode(Node::PROCESS_MODE_INHERIT);
		}
	}

	return quit ? 1 : 0;
}

EMSCRIPTEN_KEEPALIVE int godot_workers_actor_pop_event(int32_t p_actor_id, int32_t *r_kind, int32_t *r_peer_id, uint32_t *r_ptr, int32_t *r_len) {
	if (!actors.has(p_actor_id) || actors[p_actor_id].mp_peer.is_null() || !r_kind || !r_peer_id || !r_ptr || !r_len) {
		return 0;
	}
	int32_t kind = 0;
	int32_t peer_id = 0;
	const uint8_t *ptr = nullptr;
	int32_t len = 0;
	if (!actors[p_actor_id].mp_peer->pop_outgoing_event(kind, peer_id, ptr, len)) {
		return 0;
	}
	*r_kind = kind;
	*r_peer_id = peer_id;
	*r_ptr = static_cast<uint32_t>(reinterpret_cast<uintptr_t>(ptr));
	*r_len = len;
	return 1;
}

EMSCRIPTEN_KEEPALIVE char *godot_workers_actor_call_node(int32_t p_actor_id, const char *p_node_path, const char *p_method, const char *p_arg_json) {
	if (!initialized || !scene_tree || !actors.has(p_actor_id) || !p_node_path || !p_method) {
		return alloc_c_str("null");
	}
	Node *container = actors[p_actor_id].container;
	if (!container) {
		return alloc_c_str("null");
	}
	Node *node = container->get_node_or_null(NodePath(String::utf8(p_node_path)));
	if (!node) {
		return alloc_c_str("null");
	}

	int32_t prev_actor = current_actor_id;
	current_actor_id = p_actor_id;
	Callable::CallError ce;
	Variant ret;
	if (p_arg_json && p_arg_json[0] != '\0') {
		Variant arg = String::utf8(p_arg_json);
		const Variant *args[1] = { &arg };
		ret = node->callp(StringName(String::utf8(p_method)), args, 1, ce);
	} else {
		ret = node->callp(StringName(String::utf8(p_method)), nullptr, 0, ce);
	}
	current_actor_id = prev_actor;

	if (ce.error != Callable::CallError::CALL_OK) {
		print_error(vformat("actor[%d] call_node %s.%s callp error: %d (arg=%d, expected=%d)",
				p_actor_id, String::utf8(p_node_path), String::utf8(p_method), (int)ce.error, ce.argument, ce.expected));
		return alloc_c_str("null");
	}

	return alloc_c_str(ret.get_type() == Variant::STRING ? String(ret) : JSON::stringify(ret));
}

EMSCRIPTEN_KEEPALIVE char *godot_workers_actor_pop_host_call(int32_t p_actor_id) {
	if (!actors.has(p_actor_id)) {
		return nullptr;
	}
	Vector<String> &queue = actors[p_actor_id].outgoing_host_calls;
	if (queue.is_empty()) {
		return nullptr;
	}
	String next = queue[0];
	queue.remove_at(0);
	return alloc_c_str(next);
}

} // extern "C"
