/**************************************************************************/
/*  godot_workers_gdextension.h                                           */
/**************************************************************************/
/*                         This file is part of:                          */
/*                             GODOT ENGINE                               */
/*                        https://godotengine.org                         */
/**************************************************************************/

#pragma once

#ifdef WORKERS_GODOT_INTERNAL_BUILD
#include "core/extension/gdextension_interface.gen.h"
#else
#include "gdextension_interface.h"
#endif

#ifdef __cplusplus
extern "C" {
#endif

/**
 * Registers a statically linked GDExtension entry-point function with Godot's
 * GDExtensionManager. Call this from godot_workers_register_static_gdextensions().
 *
 * p_name: logical extension name or URI (automatically prefixed with "libgodot://"
 *         if not already prefixed).
 * p_init_func: the extension's GDExtensionInitializationFunction entry symbol
 *              (e.g. `gdext_rust_init` exported by Rust `gdext`).
 *
 * Returns 0 on success, non-zero on failure.
 */
int godot_workers_add_static_gdextension(const char *p_name, GDExtensionInitializationFunction p_init_func);

/**
 * Optional hook implemented by a downstream linker-kit build (e.g. generated
 * gdext_registry.c) to register all statically linked GDExtensions before
 * INITIALIZATION_LEVEL_CORE runs.
 */
void godot_workers_register_static_gdextensions(void);

#ifdef __cplusplus
}
#endif
