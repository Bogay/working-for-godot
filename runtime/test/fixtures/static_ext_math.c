/*
 * Minimal static GDExtension test fixture using the exact Godot 4 GDExtension C ABI
 * (the same C ABI exported by Rust `gdext` via `#[gdextension]`).
 *
 * Registers class `StaticExtMath` (extends RefCounted) with static method:
 *   StaticExtMath.add(a: int, b: int) -> int
 */
#include "gdextension_interface.h"

#include <stdint.h>
#include <string.h>

static GDExtensionInterfaceGetProcAddress g_get_proc_address = NULL;
static GDExtensionClassLibraryPtr g_library = NULL;

static GDExtensionInterfaceStringNameNewWithUtf8Chars fn_string_name_new = NULL;
static GDExtensionInterfaceStringNewWithUtf8Chars fn_string_new = NULL;
static GDExtensionInterfaceVariantGetPtrDestructor fn_get_destructor = NULL;
static GDExtensionInterfaceClassdbRegisterExtensionClass6 fn_register_class = NULL;
static GDExtensionInterfaceClassdbRegisterExtensionClassMethod fn_register_method = NULL;
static GDExtensionInterfaceGetVariantToTypeConstructor fn_variant_to_type = NULL;
static GDExtensionInterfaceGetVariantFromTypeConstructor fn_variant_from_type = NULL;

static GDExtensionTypeFromVariantConstructorFunc fn_variant_to_int = NULL;
static GDExtensionVariantFromTypeConstructorFunc fn_int_to_variant = NULL;

typedef struct {
	uint64_t opaque[2];
} OpaqueStringName;

typedef struct {
	uint64_t opaque[2];
} OpaqueString;

static void make_sn(OpaqueStringName *out, const char *s) {
	memset(out, 0, sizeof(*out));
	fn_string_name_new(out, s);
}

static void free_sn(OpaqueStringName *sn) {
	GDExtensionPtrDestructor dtor = fn_get_destructor(GDEXTENSION_VARIANT_TYPE_STRING_NAME);
	if (dtor) {
		dtor(sn);
	}
}

static void make_str(OpaqueString *out, const char *s) {
	memset(out, 0, sizeof(*out));
	fn_string_new(out, s);
}

static void free_str(OpaqueString *str) {
	GDExtensionPtrDestructor dtor = fn_get_destructor(GDEXTENSION_VARIANT_TYPE_STRING);
	if (dtor) {
		dtor(str);
	}
}

static void static_ext_math_add_call(
		void *p_method_userdata,
		GDExtensionClassInstancePtr p_instance,
		const GDExtensionConstVariantPtr *p_args,
		GDExtensionInt p_argument_count,
		GDExtensionVariantPtr r_return,
		GDExtensionCallError *r_error) {
	(void)p_method_userdata;
	(void)p_instance;
	if (p_argument_count != 2) {
		r_error->error = p_argument_count < 2 ? GDEXTENSION_CALL_ERROR_TOO_FEW_ARGUMENTS : GDEXTENSION_CALL_ERROR_TOO_MANY_ARGUMENTS;
		r_error->expected = 2;
		return;
	}
	int64_t a = 0;
	int64_t b = 0;
	fn_variant_to_int(&a, (GDExtensionVariantPtr)p_args[0]);
	fn_variant_to_int(&b, (GDExtensionVariantPtr)p_args[1]);
	int64_t sum = a + b;
	fn_int_to_variant(r_return, &sum);
	r_error->error = GDEXTENSION_CALL_OK;
}

static void static_ext_math_add_ptrcall(
		void *p_method_userdata,
		GDExtensionClassInstancePtr p_instance,
		const GDExtensionConstTypePtr *p_args,
		GDExtensionTypePtr r_ret) {
	(void)p_method_userdata;
	(void)p_instance;
	int64_t a = *(const int64_t *)p_args[0];
	int64_t b = *(const int64_t *)p_args[1];
	*(int64_t *)r_ret = a + b;
}

static void static_ext_math_free_instance(void *p_class_userdata, GDExtensionClassInstancePtr p_instance) {
	(void)p_class_userdata;
	(void)p_instance;
}

static void initialize_static_ext_math(void *p_userdata, GDExtensionInitializationLevel p_level) {
	(void)p_userdata;
	if (p_level != GDEXTENSION_INITIALIZATION_SCENE) {
		return;
	}

	OpaqueStringName class_name, parent_name, method_name, empty_sn, arg_a_name, arg_b_name;
	OpaqueString empty_str;
	make_sn(&class_name, "StaticExtMath");
	make_sn(&parent_name, "RefCounted");
	make_sn(&method_name, "add");
	make_sn(&empty_sn, "");
	make_sn(&arg_a_name, "a");
	make_sn(&arg_b_name, "b");
	make_str(&empty_str, "");

	GDExtensionClassCreationInfo6 class_info;
	memset(&class_info, 0, sizeof(class_info));
	class_info.is_virtual = 0;
	class_info.is_abstract = 1;
	class_info.is_exposed = 1;
	class_info.is_runtime = 0;
	class_info.free_instance_func = static_ext_math_free_instance;

	fn_register_class(g_library, &class_name, &parent_name, &class_info);

	GDExtensionPropertyInfo ret_info;
	memset(&ret_info, 0, sizeof(ret_info));
	ret_info.type = GDEXTENSION_VARIANT_TYPE_INT;
	ret_info.name = &empty_sn;
	ret_info.class_name = &empty_sn;
	ret_info.hint = 0;
	ret_info.hint_string = &empty_str;
	ret_info.usage = 0;

	GDExtensionPropertyInfo args_info[2];
	memset(args_info, 0, sizeof(args_info));
	args_info[0].type = GDEXTENSION_VARIANT_TYPE_INT;
	args_info[0].name = &arg_a_name;
	args_info[0].class_name = &empty_sn;
	args_info[0].hint_string = &empty_str;
	args_info[1].type = GDEXTENSION_VARIANT_TYPE_INT;
	args_info[1].name = &arg_b_name;
	args_info[1].class_name = &empty_sn;
	args_info[1].hint_string = &empty_str;

	GDExtensionClassMethodArgumentMetadata args_meta[2] = {
		GDEXTENSION_METHOD_ARGUMENT_METADATA_INT_IS_INT64,
		GDEXTENSION_METHOD_ARGUMENT_METADATA_INT_IS_INT64,
	};

	GDExtensionClassMethodInfo method_info;
	memset(&method_info, 0, sizeof(method_info));
	method_info.name = &method_name;
	method_info.call_func = static_ext_math_add_call;
	method_info.ptrcall_func = static_ext_math_add_ptrcall;
	method_info.method_flags = GDEXTENSION_METHOD_FLAG_STATIC;
	method_info.has_return_value = 1;
	method_info.return_value_info = &ret_info;
	method_info.return_value_metadata = GDEXTENSION_METHOD_ARGUMENT_METADATA_INT_IS_INT64;
	method_info.argument_count = 2;
	method_info.arguments_info = args_info;
	method_info.arguments_metadata = args_meta;

	fn_register_method(g_library, &class_name, &method_info);

	free_str(&empty_str);
	free_sn(&arg_b_name);
	free_sn(&arg_a_name);
	free_sn(&empty_sn);
	free_sn(&method_name);
	free_sn(&parent_name);
	free_sn(&class_name);
}

static void deinitialize_static_ext_math(void *p_userdata, GDExtensionInitializationLevel p_level) {
	(void)p_userdata;
	(void)p_level;
}

GDExtensionBool static_ext_math_init(
		GDExtensionInterfaceGetProcAddress p_get_proc_address,
		GDExtensionClassLibraryPtr p_library,
		GDExtensionInitialization *r_initialization) {
	g_get_proc_address = p_get_proc_address;
	g_library = p_library;

	fn_string_name_new = (GDExtensionInterfaceStringNameNewWithUtf8Chars)p_get_proc_address("string_name_new_with_utf8_chars");
	fn_string_new = (GDExtensionInterfaceStringNewWithUtf8Chars)p_get_proc_address("string_new_with_utf8_chars");
	fn_get_destructor = (GDExtensionInterfaceVariantGetPtrDestructor)p_get_proc_address("variant_get_ptr_destructor");
	fn_register_class = (GDExtensionInterfaceClassdbRegisterExtensionClass6)p_get_proc_address("classdb_register_extension_class6");
	fn_register_method = (GDExtensionInterfaceClassdbRegisterExtensionClassMethod)p_get_proc_address("classdb_register_extension_class_method");
	fn_variant_to_type = (GDExtensionInterfaceGetVariantToTypeConstructor)p_get_proc_address("get_variant_to_type_constructor");
	fn_variant_from_type = (GDExtensionInterfaceGetVariantFromTypeConstructor)p_get_proc_address("get_variant_from_type_constructor");

	if (!fn_string_name_new || !fn_string_new || !fn_get_destructor || !fn_register_class ||
			!fn_register_method || !fn_variant_to_type || !fn_variant_from_type) {
		return 0;
	}

	fn_variant_to_int = fn_variant_to_type(GDEXTENSION_VARIANT_TYPE_INT);
	fn_int_to_variant = fn_variant_from_type(GDEXTENSION_VARIANT_TYPE_INT);
	if (!fn_variant_to_int || !fn_int_to_variant) {
		return 0;
	}

	r_initialization->minimum_initialization_level = GDEXTENSION_INITIALIZATION_SCENE;
	r_initialization->userdata = NULL;
	r_initialization->initialize = initialize_static_ext_math;
	r_initialization->deinitialize = deinitialize_static_ext_math;
	return 1;
}
