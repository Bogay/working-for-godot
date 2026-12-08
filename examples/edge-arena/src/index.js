import { defineGodotWorker, authPresets } from "../../../runtime/src/index.js";
import wasmModule from "./godot_workers.wasm";
import createGodotWorkers from "./godot_workers.js";
import routeMatchSource from "../../../runtime/gdscript/router/route_match.gd";
import routeLocationSource from "../../../runtime/gdscript/router/route_location.gd";
import httpRequestSource from "../../../runtime/gdscript/router/http_request.gd";
import httpResponseSource from "../../../runtime/gdscript/router/http_response.gd";
import routeContextSource from "../../../runtime/gdscript/router/route_context.gd";
import appRouterSource from "../../../runtime/gdscript/router/app_router.gd";
import workersAdapterSource from "../../../runtime/gdscript/adapters/workers_adapter.gd";
import appSource from "./app.gd";
import workerScriptSource from "./worker.gd";
import arenaServerSource from "./arena_server.gd";
import spectatorHtml from "./spectator.html";

function ensureArenaState(room) {
	if (!room.state.spectators) {
		room.state.spectators = new Set();
		room.state.botCount = 0;
	}
	return room.state;
}

function buildSpectatorPayload(room) {
	const st = ensureArenaState(room);
	const stateJson = room.callNode("Main", "get_state_json", "");
	const state = JSON.parse(stateJson);
	st.botCount = state?.bot_count ?? st.botCount;
	return {
		type: "snapshot",
		room: room.actorName,
		initMs: room.initMs,
		peers: room.peers.size,
		bots: st.botCount,
		spectators: st.spectators.size,
		state,
	};
}

function broadcastSpectatorState(room) {
	const st = ensureArenaState(room);
	if (st.spectators.size === 0) {
		return;
	}
	const encoded = JSON.stringify(buildSpectatorPayload(room));
	for (const ws of [...st.spectators]) {
		try {
			ws.send(encoded);
		} catch (_) {
			st.spectators.delete(ws);
		}
	}
}

function maybeClearIdleBots(room) {
	const st = ensureArenaState(room);
	if (room.peers.size === 0 && st.spectators.size === 0 && st.botCount > 0) {
		room.callNode("Main", "clear_bots", "");
		st.botCount = 0;
	}
	room.maybeStopTicker();
}

function handleControlAction(room, action, extraArg = "") {
	const st = ensureArenaState(room);
	let result = { ok: false, error: "Unknown action" };
	if (action === "add_bot") {
		result = JSON.parse(room.callNode("Main", "add_bot", extraArg));
		st.botCount = result?.bot_count ?? st.botCount;
		room.ensureTicker();
	} else if (action === "clear_bots") {
		result = JSON.parse(room.callNode("Main", "clear_bots", ""));
		st.botCount = result?.bot_count ?? 0;
		maybeClearIdleBots(room);
	} else if (action === "reset") {
		result = JSON.parse(room.callNode("Main", "reset_arena", ""));
	}
	room.drainOutbox();
	broadcastSpectatorState(room);
	return result;
}

const { GodotActor, worker, ready } = defineGodotWorker({
	wasmModule,
	createGodotWorkers,
	scripts: {
		"res://wfg/router/route_match.gd": routeMatchSource,
		"res://wfg/router/route_location.gd": routeLocationSource,
		"res://wfg/router/http_request.gd": httpRequestSource,
		"res://wfg/router/http_response.gd": httpResponseSource,
		"res://wfg/router/route_context.gd": routeContextSource,
		"res://wfg/router/app_router.gd": appRouterSource,
		"res://wfg/adapters/workers_adapter.gd": workersAdapterSource,
		"res://app.gd": appSource,
		"res://arena_server.gd": arenaServerSource,
	},
	mainScript: "res://arena_server.gd",
	httpScript: workerScriptSource,
	httpRouter: true,
	actorPrefix: "/room/",
	defaultActor: "arena-1",
	tickMs: 50,
	auth: authPresets.none(),

	onInit(room) {
		ensureArenaState(room);
		room.callNode("Main", "set_room_name", room.actorName);
	},

	shouldKeepTicking(room) {
		return ensureArenaState(room).botCount > 0;
	},

	onTick(room) {
		broadcastSpectatorState(room);
	},

	onPeerConnect(room) {
		broadcastSpectatorState(room);
	},

	onBeforePeerDisconnect(room) {
		broadcastSpectatorState(room);
	},

	onPeerDisconnect(room) {
		maybeClearIdleBots(room);
		broadcastSpectatorState(room);
	},

	async onFetch(room, request, url) {
		if (url.pathname.startsWith("/spectate/")) {
			const upgrade = request.headers.get("Upgrade");
			if (!upgrade || upgrade.toLowerCase() !== "websocket") {
				return new Response("Expected WebSocket upgrade", { status: 426 });
			}

			const roomName = url.pathname.slice("/spectate/".length).split("/")[0] || "arena-1";
			await room.ensureReady(roomName);
			const st = ensureArenaState(room);

			const pair = new WebSocketPair();
			const [client, server] = Object.values(pair);
			server.accept();

			st.spectators.add(server);
			try {
				server.send(JSON.stringify(buildSpectatorPayload(room)));
			} catch (_) {
				st.spectators.delete(server);
			}

			server.addEventListener("message", (event) => {
				if (typeof event.data !== "string") return;
				try {
					const msg = JSON.parse(event.data);
					if (msg?.type === "add_bot" || msg?.type === "clear_bots" || msg?.type === "reset") {
						handleControlAction(room, msg.type, typeof msg.name === "string" ? msg.name : "");
					}
				} catch (_) {
					// Ignore malformed spectator command
				}
			});

			const onCloseSpectator = () => {
				st.spectators.delete(server);
				maybeClearIdleBots(room);
			};
			server.addEventListener("close", onCloseSpectator);
			server.addEventListener("error", onCloseSpectator);

			return new Response(null, { status: 101, webSocket: client });
		}

		if (url.pathname.startsWith("/api/room/")) {
			const rest = url.pathname.slice("/api/room/".length);
			const parts = rest.split("/").filter(Boolean);
			await room.ensureReady(parts[0] || "arena-1");

			if (request.method === "GET" && parts.length <= 1) {
				return Response.json(buildSpectatorPayload(room));
			}
			if (request.method === "POST" && parts[1] === "bot") {
				return Response.json(handleControlAction(room, "add_bot"));
			}
			if (request.method === "POST" && parts[1] === "clear-bots") {
				return Response.json(handleControlAction(room, "clear_bots"));
			}
			if (request.method === "POST" && parts[1] === "reset") {
				return Response.json(handleControlAction(room, "reset"));
			}
		}

		return null;
	},

	async onHttpFetch(request) {
		const url = new URL(request.url);
		if (url.pathname === "/" && request.method === "GET") {
			return new Response(spectatorHtml, {
				headers: { "content-type": "text/html; charset=utf-8" },
			});
		}
		return null;
	},
});
await ready;

export { GodotActor };
export default worker;
