import { defineGodotWorker, authPresets } from "../../../runtime/src/index.js";
import wasmModule from "../../worker-demo/src/godot_workers.wasm";
import createGodotWorkers from "../../worker-demo/src/godot_workers.js";
import dataClassSource from "../../ui-router/addons/ui_router/data/data_class.gd";
import chatMessageSource from "../shared/chat_message.gd";
import chatMemberSource from "../shared/chat_member.gd";
import chatServerSource from "./chat_server.gd";
import workerScriptSource from "./worker.gd";

function persistDirtyHistory(room) {
	const dirtyJson = room.callNode("Main", "take_dirty_history_json", "");
	if (!dirtyJson) {
		return;
	}
	try {
		const parsed = JSON.parse(dirtyJson);
		room.ctx.waitUntil(room.ctx.storage.put("history", parsed));
	} catch (err) {
		console.error(`[ChatActor:${room.actorName}] failed to persist history:`, err);
	}
}

const { GodotActor, worker } = defineGodotWorker({
	wasmModule,
	createGodotWorkers,
	scripts: {
		"res://addons/ui_router/data/data_class.gd": dataClassSource,
		"res://shared/chat_message.gd": chatMessageSource,
		"res://shared/chat_member.gd": chatMemberSource,
		"res://chat_server.gd": chatServerSource,
	},
	mainScript: "res://chat_server.gd",
	httpScript: workerScriptSource,
	actorPrefix: "/room/",
	defaultActor: "lobby",
	tickMs: 0, // 100% event-driven Durable Object — zero polling overhead
	auth: authPresets.jwt({
		secretEnv: "JWT_SECRET",
		queryParam: "token",
		allowGuest: true,
	}),
	spaFallback: {
		prefix: "/",
		indexPath: "/index.html",
	},

	async onInit(room) {
		room.callNode("Main", "set_room_name", room.actorName);
		const stored = await room.ctx.storage.get("history");
		if (Array.isArray(stored) && stored.length > 0) {
			room.callNode("Main", "load_history_json", JSON.stringify(stored));
		}
	},

	onPacket(room) {
		persistDirtyHistory(room);
	},

	onPeerDisconnect(room) {
		persistDirtyHistory(room);
	},

	async onFetch(room, request, url) {
		if (url.pathname.startsWith("/api/room/") && request.method === "GET") {
			const roomName = url.pathname.slice("/api/room/".length).split("/")[0] || "lobby";
			await room.ensureReady(roomName);
			const stateJson = room.callNode("Main", "get_state_json", "");
			return Response.json({
				room: room.actorName,
				initMs: room.initMs,
				peers: room.peers.size,
				state: JSON.parse(stateJson),
			});
		}
		return null;
	},

	async onHttpFetch(request, env, _ctx, helpers) {
		const url = new URL(request.url);

		// Demo login endpoint: mints a signed HS256 JWT so clients can connect with a verified badge.
		if (url.pathname === "/api/login" && request.method === "POST") {
			let body = {};
			try {
				body = await request.json();
			} catch (_) {
				return Response.json({ ok: false, error: "Invalid JSON body" }, { status: 400 });
			}
			const rawName = typeof body.name === "string" ? body.name.trim() : "";
			const name = rawName.replace(/[^a-zA-Z0-9 _-]/g, "").slice(0, 24);
			if (!name) {
				return Response.json({ ok: false, error: "Name is required" }, { status: 400 });
			}
			const secret = env?.JWT_SECRET;
			if (!secret) {
				return Response.json({ ok: false, error: "JWT_SECRET not configured" }, { status: 500 });
			}
			const token = await authPresets.signJwt({ sub: name, role: "member" }, secret, 3600);
			return Response.json({ ok: true, name, token });
		}

		if (url.pathname.startsWith("/api/room/")) {
			const actorName = helpers.extractActorName(url.pathname, "/api/room/");
			return helpers.getActorStub(env, actorName).fetch(request);
		}

		return null;
	},
});

export { GodotActor };
export default worker;
