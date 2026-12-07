# working-for-godot

Run **GDScript** and Godot **`@rpc`** on **Cloudflare Workers & Durable Objects**.

**working-for-godot** (CLI: `wfg`) compiles a custom headless Godot 4.7 platform (`platform/workers`) to WebAssembly, pairs it with an extensible JavaScript glue runtime (`runtime/`), and lets your Godot client talk directly to your edge server using built-in `@rpc`, `SceneTree`, `await`, synchronous Durable Object SQLite (`CFStorage.sql`), and async Cloudflare bindings (`await CFEnv.*`).

## Highlights

- **Zero Godot Core Patches**: Everything lives inside `platform/workers/` (~1,400 lines of C++).
- **Inverted Main Loop**: Event-driven C ABI driven by Cloudflare Workers / Durable Objects (`step()`, `peer_packet()`, `pop_event()`).
- **Native `@rpc` over Durable Objects**: Drop-in `WorkersMultiplayerPeer` works with stock Godot `WebSocketMultiplayerPeer` clients unmodified.
- **Two Bridges to Cloudflare**:
  - Synchronous `EM_JS` bridge for Durable Object SQLite (`CFStorage.sql(...)`).
  - Asynchronous queue + `CFPromise` signal bridge for `fetch()`, KV, D1, and DO-to-DO calls (`await CFEnv.fetch(...).completed`).
- **Full-Stack GDScript & Zero-JS Codegen**: Declarative `godot.worker.json` + pure GDScript CLI (`wfg build`).
- **Static GDExtension Linker Kit**: Statically link Rust (`gdext`) or C++ (`godot-cpp`) extensions into `godot_workers.wasm` via `wfg link` without rebuilding Godot from scratch.

## Repository Layout

| Directory | Purpose |
| :--- | :--- |
| [`platform/workers/`](./platform/workers/) | Custom headless Godot 4.7 WASM platform (`WorkersMultiplayerPeer`, `CFRequest`/`CFResponse`, `CFPromise`, `CFStorage`, `CFEnv`, static GDExtension Linker Kit). |
| [`runtime/`](./runtime/) | Reusable Cloudflare Workers JS runtime (`defineGodotWorker`, multi-DO orchestration, hibernation, auth presets, host bridges, and Worker/DO lifecycle hooks). |
| [`cli/`](./cli/) | Pure GDScript CLI (`wfg build`, `wfg link`) for zero-JS Worker codegen and static GDExtension linking. |
| [`examples/edge-arena/`](./examples/edge-arena/) | **Edge Arena** — 20 Hz server-authoritative multiplayer `@rpc` arena + live spectator UI + bots + chunked Web client loader. |
| [`examples/multiplayer-pong/`](./examples/multiplayer-pong/) | **Multiplayer Pong** — Zero-JS Dedicated Server port of Godot's official `networking/multiplayer_pong` demo (`wfg build` + `godot.worker.json`). |
| [`examples/chat/`](./examples/chat/) | **Workers Chat** — Event-driven (`tickMs: 0`) chat rooms with edge HS256 JWT auth, shared `DataClass` models, and DO storage persistence. |

## Building the Engine WASM

Clone Godot 4.7 alongside this repository (or set `GODOT_SRC=/path/to/godot`), copy `platform/workers/` into `godot/platform/workers/`, and build with Emscripten + SCons:

```bash
cp -r platform/workers /path/to/godot/platform/workers
GODOT_SRC=/path/to/godot just build-engine
```

This produces `godot_workers.js`, `godot_workers.wasm` (~14 MB, well under Cloudflare Workers' 64 MiB uncompressed limit), and the prebuilt `linker-kit/` for `wfg link`.

> **Note:** Cold-starting the headless Godot WASM inside a Durable Object takes tens of milliseconds (~50 ms for lightweight rooms), which exceeds Workers Free's 10 ms CPU limit. Deploying live requires the **Workers Paid** plan.

## Quickstart

Run unit tests from the repository root with [`just`](https://github.com/casey/just):

```bash
just test-runtime
just test-cli
```

Use the CLI (`wfg`):

```bash
just wfg help
just wfg build --config godot.worker.json
just wfg link --kit /path/to/linker-kit --ext gdext_rust_init=libmy_ext.a
```

Run an example locally (after placing the built `godot_workers.wasm` into the example's `src/`):

```bash
cd examples/edge-arena && wrangler dev
```

## License

MIT — see [LICENSE](./LICENSE).
