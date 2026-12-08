import os
import sys
from pathlib import Path
from typing import TYPE_CHECKING

from SCons.Util import WhereIs

from methods import get_compiler_version, print_error, print_info
from platform_methods import validate_arch

if TYPE_CHECKING:
    from SCons.Script.SConscript import SConsEnvironment


def get_name():
    return "Workers"


def can_build():
    return WhereIs("emcc") is not None


def get_tools(env: "SConsEnvironment"):
    return ["cc", "c++", "ar", "link"]


def get_opts():
    from SCons.Variables import BoolVariable, EnumVariable

    return [
        ("initial_memory", "Initial WASM memory (in MiB)", 16),
        ("stack_size", "WASM stack size (in KiB)", 1024),
        EnumVariable(
            "use_assertions", "Use Emscripten runtime assertions", "auto", ["auto", "no", "yes", "extra"], ignorecase=2
        ),
        BoolVariable("wasm_simd", "Use WebAssembly SIMD to improve CPU performance", True),
    ]


def get_flags():
    return {
        "arch": "wasm32",
        "target": "template_release",
        "threads": False,
        "builtin_pcre2_with_jit": False,
        "rendering_device": False,
        "opengl3": False,
        "vulkan": False,
        "disable_3d": True,
        "disable_advanced_gui": True,
        "disable_physics_2d": True,
        "disable_physics_3d": True,
        "disable_navigation_2d": True,
        "disable_navigation_3d": True,
        "disable_xr": True,
        "modules_enabled_by_default": False,
        "module_gdscript_enabled": True,
        "module_multiplayer_enabled": True,
        "optimize": "size",
        "lto": "thin",
    }


def library_emitter(target, source, env):
    env.Depends(source, env.Value(get_compiler_version(env)))
    return target, source


def configure(env: "SConsEnvironment"):
    env["CC"] = "emcc"
    env["CXX"] = "em++"
    env["AR"] = "emar"
    env["RANLIB"] = "emranlib"

    cc_version = get_compiler_version(env)
    cc_semver = (cc_version["major"], cc_version["minor"], cc_version["patch"])
    if cc_semver < (3, 1, 0):
        print_error("Godot Workers requires Emscripten 3.1.0+. Detected: {}.{}.{}".format(*cc_semver))
        sys.exit(255)

    env.Append(LIBEMITTER=[library_emitter])

    validate_arch(env["arch"], get_name(), ["wasm32"])

    try:
        env["initial_memory"] = int(env["initial_memory"])
    except Exception:
        print_error("Initial memory must be a valid integer")
        sys.exit(255)

    emcc_path = Path(str(WhereIs("emcc")))
    while emcc_path.is_symlink():
        emcc_path = emcc_path.readlink()  # type: ignore[attr-defined]
    emscripten_include_path = emcc_path.parent.joinpath("cache", "sysroot", "include")
    env.Append(CPPPATH=[emscripten_include_path])

    if env["use_assertions"] == "auto":
        env["use_assertions"] = "yes" if env.debug_features else "no"
    if env["use_assertions"] == "yes":
        print_info("Building with runtime assertions.")
        env.Append(LINKFLAGS=["-sASSERTIONS=1"])
    elif env["use_assertions"] == "extra":
        print_info("Building with runtime assertions with extra tests.")
        env.Append(LINKFLAGS=["-sASSERTIONS=2"])

    env.Append(LINKFLAGS=[f"-sINITIAL_MEMORY={env['initial_memory']}MB"])
    env.Append(LINKFLAGS=[f"-sSTACK_SIZE={env['stack_size']}KB"])

    env["ENV"] = os.environ

    if env["lto"] == "auto":
        env["lto"] = "thin"
    if env["lto"] != "none":
        if env["lto"] == "thin":
            env.Append(CCFLAGS=["-flto=thin"])
            env.Append(LINKFLAGS=["-flto=thin"])
        else:
            env.Append(CCFLAGS=["-flto"])
            env.Append(LINKFLAGS=["-flto"])

    env["ARCOM_POSIX"] = env["ARCOM"].replace("$TARGET", "$TARGET.posix").replace("$SOURCES", "$SOURCES.posix")
    env["ARCOM"] = "${TEMPFILE('$ARCOM_POSIX','$ARCOMSTR')}"

    env["OBJPREFIX"] = ""
    env["OBJSUFFIX"] = ".o"
    env["PROGPREFIX"] = ""
    env["PROGSUFFIX"] = ""
    env["LIBPREFIX"] = "lib"
    env["LIBSUFFIX"] = ".a"
    env["LIBPREFIXES"] = ["$LIBPREFIX"]
    env["LIBSUFFIXES"] = ["$LIBSUFFIX"]

    env.Prepend(CPPPATH=["#platform/workers"])
    env.Append(
        CPPDEFINES=[
            "WEB_ENABLED",
            "WORKERS_ENABLED",
            "UNIX_ENABLED",
            "UNIX_SOCKET_UNAVAILABLE",
            "GDSCRIPT_NO_LSP",
        ]
    )

    if env["wasm_simd"]:
        env.Append(CCFLAGS=["-msimd128"])

    env.Append(CCFLAGS=["-ffunction-sections", "-fdata-sections", "-sSUPPORT_LONGJMP='wasm'"])
    env.Append(
        LINKFLAGS=[
            "-Wl,--gc-sections",
            "-sSUPPORT_LONGJMP='wasm'",
            "-sENVIRONMENT=worker",
            "-sMODULARIZE=1",
            "-sEXPORT_ES6=1",
            "-sEXPORT_NAME='GodotWorkers'",
            "-sALLOW_MEMORY_GROWTH=1",
            "-sMAXIMUM_MEMORY=96MB",
            "-sINVOKE_RUN=0",
            "-sEXIT_RUNTIME=0",
            "-sFILESYSTEM=0",
        ]
    )

    env["EXPORTED_FUNCTIONS"] = [
        "_godot_workers_init",
        "_godot_workers_reseed_rng",
        "_godot_workers_load_gdscript",
        "_godot_workers_call_fetch",
        "_godot_workers_call_fetch_ex",
        "_godot_workers_free_str",
        "_godot_workers_mount_file",
        "_godot_workers_precompile_script",
        "_godot_workers_load_node_script",
        "_godot_workers_mp_start_server",
        "_godot_workers_peer_connect",
        "_godot_workers_peer_disconnect",
        "_godot_workers_peer_packet",
        "_godot_workers_step",
        "_godot_workers_pop_event",
        "_godot_workers_call_node",
        "_godot_workers_pop_host_call",
        "_godot_workers_resolve_host_call",
        "_godot_workers_actor_create",
        "_godot_workers_actor_destroy",
        "_godot_workers_actor_peer_connect",
        "_godot_workers_actor_peer_disconnect",
        "_godot_workers_actor_peer_packet",
        "_godot_workers_actor_step",
        "_godot_workers_actor_pop_event",
        "_godot_workers_actor_call_node",
        "_godot_workers_actor_pop_host_call",
        "_malloc",
        "_free",
    ]
    env["EXPORTED_RUNTIME_METHODS"] = [
        "ccall",
        "cwrap",
        "UTF8ToString",
        "stringToUTF8",
        "lengthBytesUTF8",
        "HEAPU8",
        "HEAP32",
    ]
