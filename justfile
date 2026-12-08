set shell := ["bash", "-euo", "pipefail", "-c"]

godot := env("GODOT_BIN", "godot")
godot_src := env("GODOT_SRC", "godot")
xdg_base := justfile_directory() / ".tmp/godot"
em_cache := env("EM_CACHE", justfile_directory() / ".emcache")
em_tmp := env("TMPDIR", justfile_directory() / ".emtmp")

default:
    @just --list

# Run the pure GDScript CLI (`wfg`) (e.g. `just wfg help`)
wfg *args:
    @mkdir -p "{{xdg_base}}-data" "{{xdg_base}}-cfg" "{{xdg_base}}-cache"
    @if [ ! -f cli/.godot/global_script_class_cache.cfg ]; then \
        XDG_DATA_HOME="{{xdg_base}}-data" XDG_CONFIG_HOME="{{xdg_base}}-cfg" XDG_CACHE_HOME="{{xdg_base}}-cache" \
            "{{godot}}" --headless --path "{{justfile_directory()}}/cli" --import >/dev/null; \
    fi
    XDG_DATA_HOME="{{xdg_base}}-data" XDG_CONFIG_HOME="{{xdg_base}}-cfg" XDG_CACHE_HOME="{{xdg_base}}-cache" \
        "{{godot}}" --headless --path "{{justfile_directory()}}/cli" -- {{args}}

# Generate Worker entry module from wfg.json
build-worker config="wfg.json" *args:
    @just wfg build --config "{{config}}" {{args}}

# Link static GDExtension archive(s) against the prebuilt .a linker kit
link-worker *args:
    @just wfg link {{args}}

# Build headless Godot Workers WASM + prebuilt .a linker kit
build-engine jobs="8":
    @mkdir -p "{{em_cache}}" "{{em_tmp}}"
    cp -r platform/workers "{{godot_src}}/platform/"
    cd "{{godot_src}}" && TMPDIR="{{em_tmp}}" EM_CACHE="{{em_cache}}" \
        scons platform=workers -j{{jobs}} bin/godot_workers.workers.template_release.wasm32.nothreads.js linker-kit

# Refresh only the prebuilt .a linker kit manifest & archives
build-linker-kit jobs="8":
    @mkdir -p "{{em_cache}}" "{{em_tmp}}"
    cd "{{godot_src}}" && TMPDIR="{{em_tmp}}" EM_CACHE="{{em_cache}}" \
        scons platform=workers -j{{jobs}} linker-kit

# Sync runtime/src/*.js and runtime/gdscript/*.gd into cli's embedded directories
sync-runtime:
    cp runtime/src/index.js runtime/src/worker.js runtime/src/durable_object.js runtime/src/host_bridge.js runtime/src/auth.js cli/addons/workers_cli/runtime/
    mkdir -p cli/addons/workers_cli/gdscript/router cli/addons/workers_cli/gdscript/adapters
    cp runtime/gdscript/router/*.gd cli/addons/workers_cli/gdscript/router/
    cp runtime/gdscript/adapters/workers_adapter.gd cli/addons/workers_cli/gdscript/adapters/

# Run runtime unit tests
test-runtime:
    cd runtime && node --test test/*.test.mjs

# Run GDScript CLI unit tests
test-cli:
    @mkdir -p "{{xdg_base}}-data" "{{xdg_base}}-cfg" "{{xdg_base}}-cache"
    @if [ ! -f cli/.godot/global_script_class_cache.cfg ]; then \
        XDG_DATA_HOME="{{xdg_base}}-data" XDG_CONFIG_HOME="{{xdg_base}}-cfg" XDG_CACHE_HOME="{{xdg_base}}-cache" \
            "{{godot}}" --headless --path cli --import >/dev/null; \
    fi
    XDG_DATA_HOME="{{xdg_base}}-data" XDG_CONFIG_HOME="{{xdg_base}}-cfg" XDG_CACHE_HOME="{{xdg_base}}-cache" \
        "{{godot}}" --headless --path cli -s tests/run_tests.gd

# Run unit tests
test: test-runtime test-cli

# Run local wrangler dev server for an example (e.g. `just dev examples/edge-arena`)
dev app="examples/edge-arena":
    cd "{{app}}" && wrangler dev
