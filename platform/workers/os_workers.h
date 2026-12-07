/**************************************************************************/
/*  os_workers.h                                                          */
/**************************************************************************/
/*                         This file is part of:                          */
/*                             GODOT ENGINE                               */
/*                        https://godotengine.org                         */
/**************************************************************************/

#pragma once

#include "drivers/unix/os_unix.h"

class OS_Workers : public OS_Unix {
	MainLoop *main_loop = nullptr;

protected:
	void delete_main_loop() override;
	void finalize() override;
	bool _check_internal_feature_support(const String &p_feature) override;

public:
	static OS_Workers *get_singleton();

	void initialize() override;

	void initialize_joypads() override {}
	void set_main_loop(MainLoop *p_main_loop) override;
	MainLoop *get_main_loop() const override;

	Error execute(const String &p_path, const List<String> &p_arguments, String *r_pipe = nullptr, int *r_exitcode = nullptr, bool read_stderr = false, Mutex *p_pipe_mutex = nullptr, bool p_open_console = false) override;
	Dictionary execute_with_pipe(const String &p_path, const List<String> &p_arguments, bool p_blocking = true) override;
	Error create_process(const String &p_path, const List<String> &p_arguments, ProcessID *r_child_id = nullptr, bool p_open_console = false) override;
	Error kill(const ProcessID &p_pid) override;
	int get_process_id() const override;
	bool is_process_running(const ProcessID &p_pid) const override;
	int get_process_exit_code(const ProcessID &p_pid) const override;
	int get_processor_count() const override;
	String get_unique_id() const override;
	int get_default_thread_pool_size() const override;

	String get_executable_path() const override;
	Error shell_open(const String &p_uri) override;
	String get_name() const override;

	String get_cache_path() const override;
	String get_config_path() const override;
	String get_data_path() const override;
	String get_user_data_dir(const String &p_user_dir) const override;

	Error get_entropy(uint8_t *r_buffer, int p_bytes) override;
	void alert(const String &p_alert, const String &p_title = "ALERT!") override;
	Error open_dynamic_library(const String &p_path, void *&p_library_handle, GDExtensionData *p_data = nullptr) override;
	Error move_to_trash(const String &p_path) override;
};
