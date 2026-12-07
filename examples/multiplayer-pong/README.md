# Multiplayer Pong (`working-for-godot` Port)

A zero-JS Cloudflare Workers Durable Object port of Godot's official [`networking/multiplayer_pong`](https://github.com/godotengine/godot-demo-projects/tree/master/networking/multiplayer_pong) demo.

## Credit

Game design, field dimensions (`640x400`), paddle speed (`150`), ball speed (`100`, `+delta`, `1.1x` on bounce), and win condition (`10` points) are adapted from the official [Godot Demo Projects — Multiplayer Pong](https://github.com/godotengine/godot-demo-projects/tree/master/networking/multiplayer_pong) (MIT License, Copyright Godot Engine contributors).

## What Changed for Cloudflare Workers

| Aspect | Official `multiplayer_pong` | `working-for-godot` Port |
| :--- | :--- | :--- |
| **Transport** | `ENetMultiplayerPeer` (UDP) | `WebSocketMultiplayerPeer` → Durable Object `WorkersMultiplayerPeer` |
| **Topology** | Listen server (host `id = 1` is also Left Player) | Dedicated server (`id = 1` is the DO; first two peers get `left` and `right`, extra peers spectate) |
| **Collision** | `Area2D` (`area_entered` signal) + `.tscn` sprites | Pure-math AABB collision in headless `src/pong_server.gd` (compatible with default physics-off `godot_workers.wasm`) |
| **Worker Entry** | N/A | Zero hand-written JS — generated from `godot.worker.json` via `wfg build` |

## Running Locally

1. Copy your built `godot_workers.js` and `godot_workers.wasm` into `src/`.
2. Generate the Worker entry module (`build/index.js`) with `wfg build`:

```bash
# From the repository root:
just wfg build --config examples/multiplayer-pong/godot.worker.json
```

3. Start the local Durable Object server:

```bash
cd examples/multiplayer-pong
wrangler dev --port 8787
```

4. Open two instances of `client/` in Godot 4.7 and join `ws://localhost:8787/room/pong-1`.
