/**************************************************************************/
/*  os_workers.cpp                                                        */
/**************************************************************************/
/*                         This file is part of:                          */
/*                             GODOT ENGINE                               */
/*                        https://godotengine.org                         */
/**************************************************************************/

#include "os_workers.h"

#include "core/io/file_access_memory.h"
#include "core/io/http_client.h"
#include "core/os/main_loop.h"
#include "core/os/os.h"
#include "platform/web/api/javascript_bridge_singleton.h"
#include "platform/web/ip_web.h"

#include <emscripten.h>

HTTPClient *(*HTTPClient::_create)(bool p_notify_postinitialize) = nullptr;

void JavaScriptBridge::download_buffer(Vector<uint8_t> p_arr, const String &p_name, const String &p_mime) {}
bool JavaScriptBridge::pwa_needs_update() const { return false; }
Error JavaScriptBridge::pwa_update() { return ERR_UNAVAILABLE; }
void JavaScriptBridge::force_fs_sync() {}

OS_Workers *OS_Workers::get_singleton() {
	return static_cast<OS_Workers *>(OS::get_singleton());
}

void OS_Workers::initialize() {
	OS_Unix::initialize_core();
	IPWeb::make_default();
	FileAccess::make_default<FileAccessMemory>(FileAccess::ACCESS_RESOURCES);
}

void OS_Workers::set_main_loop(MainLoop *p_main_loop) {
	main_loop = p_main_loop;
}

MainLoop *OS_Workers::get_main_loop() const {
	return main_loop;
}

void OS_Workers::delete_main_loop() {
	if (main_loop) {
		memdelete(main_loop);
		main_loop = nullptr;
	}
}

void OS_Workers::finalize() {
	delete_main_loop();
}

bool OS_Workers::_check_internal_feature_support(const String &p_feature) {
	if (p_feature == "workers" || p_feature == "web") {
		return true;
	}
	return false;
}

Error OS_Workers::execute(const String &p_path, const List<String> &p_arguments, String *r_pipe, int *r_exitcode, bool read_stderr, Mutex *p_pipe_mutex, bool p_open_console) {
	return ERR_UNAVAILABLE;
}

Dictionary OS_Workers::execute_with_pipe(const String &p_path, const List<String> &p_arguments, bool p_blocking) {
	return Dictionary();
}

Error OS_Workers::create_process(const String &p_path, const List<String> &p_arguments, ProcessID *r_child_id, bool p_open_console) {
	return ERR_UNAVAILABLE;
}

Error OS_Workers::kill(const ProcessID &p_pid) {
	return ERR_UNAVAILABLE;
}

int OS_Workers::get_process_id() const {
	return 1;
}

bool OS_Workers::is_process_running(const ProcessID &p_pid) const {
	return false;
}

int OS_Workers::get_process_exit_code(const ProcessID &p_pid) const {
	return -1;
}

int OS_Workers::get_processor_count() const {
	return 1;
}

String OS_Workers::get_unique_id() const {
	return "cloudflare-worker";
}

int OS_Workers::get_default_thread_pool_size() const {
	return 1;
}

String OS_Workers::get_executable_path() const {
	return "godot_workers";
}

Error OS_Workers::shell_open(const String &p_uri) {
	return ERR_UNAVAILABLE;
}

String OS_Workers::get_name() const {
	return "Workers";
}

String OS_Workers::get_cache_path() const {
	return "/tmp";
}

String OS_Workers::get_config_path() const {
	return "/tmp";
}

String OS_Workers::get_data_path() const {
	return "/tmp";
}

String OS_Workers::get_user_data_dir(const String &p_user_dir) const {
	return "/tmp";
}

Error OS_Workers::get_entropy(uint8_t *r_buffer, int p_bytes) {
	EM_ASM({
		const buf = HEAPU8.subarray($0, $0 + $1);
		try {
			crypto.getRandomValues(buf);
		} catch (_) {
			// Cloudflare Workers disallows crypto.getRandomValues() in global scope during startup.
			// Fall back to a deterministic PRNG so global pre-initialization succeeds cleanly.
			let s = (Module._wfgStartupRngState || 0x12345678) >>> 0;
			for (let i = 0; i < buf.length; i++) {
				s = (Math.imul(s, 1664525) + 1013904223) >>> 0;
				buf[i] = s & 0xff;
			}
			Module._wfgStartupRngState = s;
		}
	}, r_buffer, p_bytes);
	return OK;
}

void OS_Workers::alert(const String &p_alert, const String &p_title) {
	::print_error(vformat("[%s] %s", p_title, p_alert));
}

Error OS_Workers::open_dynamic_library(const String &p_path, void *&p_library_handle, GDExtensionData *p_data) {
	return ERR_UNAVAILABLE;
}

Error OS_Workers::move_to_trash(const String &p_path) {
	return ERR_UNAVAILABLE;
}
