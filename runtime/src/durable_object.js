import { DurableObject } from "cloudflare:workers";
import { executeAsyncHostCall, handleSyncHostCall } from "./host_bridge.js";

export function sanitizeActorName(raw, fallback = "default") {
	return (raw || "").replace(/[^a-zA-Z0-9_-]/g, "").slice(0, 32) || fallback;
}

export function extractActorName(pathname, prefix, fallback = "default") {
	const raw = pathname.slice(prefix.length).split("/")[0] || fallback;
	return sanitizeActorName(raw, fallback);
}

export const sanitizeRoomName = sanitizeActorName;
export const extractRoomName = extractActorName;

export function polyfillEmscriptenGlobals() {
	if (typeof globalThis.self === "undefined") {
		globalThis.self = globalThis;
	}
	if (typeof globalThis.self.location === "undefined") {
		globalThis.self.location = { href: "https://worker.local/" };
	}
}

export function mountFileIntoModule(mod, resPath, source) {
	const bytes = typeof source === "string" ? new TextEncoder().encode(source) : source;
	const ptr = mod._malloc(bytes.length);
	if (!ptr && bytes.length > 0) {
		throw new Error(`Failed to allocate buffer for ${resPath}`);
	}
	try {
		mod.HEAPU8.set(bytes, ptr);
		const rc = mod.ccall(
			"godot_workers_mount_file",
			"number",
			["string", "number", "number"],
			[resPath, ptr, bytes.length]
		);
		if (rc !== 0) {
			throw new Error(`godot_workers_mount_file(${resPath}) failed with code ${rc}`);
		}
	} finally {
		mod._free(ptr);
	}
}

export async function instantiateGodotModule(wasmModule, createGodotWorkers) {
	polyfillEmscriptenGlobals();
	return createGodotWorkers({
		instantiateWasm(imports, receiveInstance) {
			if (wasmModule instanceof WebAssembly.Module) {
				try {
					const instance = new WebAssembly.Instance(wasmModule, imports);
					receiveInstance(instance, wasmModule);
					return {};
				} catch (_) {
					// Fall back to async instantiation if synchronous instantiation is disallowed
				}
			}
			WebAssembly.instantiate(wasmModule, imports).then((instance) => {
				receiveInstance(instance, wasmModule);
			});
			return {};
		},
	});
}

/**
 * Coordinates a single shared pre-warmed Godot WASM instance per Workers isolate.
 * Can be awaited in module global scope (Cloudflare's 1,000 ms startup budget) so
 * every actor cold start runs in < 1 ms CPU inside the request/DO invocation.
 */
export function createSharedGodotRuntime(options) {
	const {
		wasmModule,
		createGodotWorkers,
		scripts = {},
		precompileScripts = [],
		httpScript = null,
	} = options;

	let modulePromise = null;
	const mountedScripts = new Set();
	let httpScriptLoaded = false;
	let rngReseeded = false;

	function ensureRngReseeded(mod) {
		if (!rngReseeded && mod && typeof mod._godot_workers_reseed_rng === "function") {
			rngReseeded = true;
			mod._godot_workers_reseed_rng();
		}
	}

	function ensureScriptsMounted(mod, extraScripts) {
		if (!extraScripts) {
			return;
		}
		for (const [resPath, source] of Object.entries(extraScripts)) {
			if (mountedScripts.has(resPath)) {
				continue;
			}
			mountFileIntoModule(mod, resPath, source);
			mountedScripts.add(resPath);
		}
	}

	function initShared() {
		if (!modulePromise) {
			modulePromise = (async () => {
				const mod = await instantiateGodotModule(wasmModule, createGodotWorkers);
				const initRc = mod._godot_workers_init();
				if (initRc !== 0) {
					throw new Error(`godot_workers_init failed with code ${initRc}`);
				}
				ensureScriptsMounted(mod, scripts);
				if (typeof mod._godot_workers_precompile_script === "function") {
					const seen = new Set();
					for (const resPath of precompileScripts) {
						if (!resPath || seen.has(resPath)) {
							continue;
						}
						seen.add(resPath);
						const rc = mod.ccall("godot_workers_precompile_script", "number", ["string"], [resPath]);
						if (rc !== 0) {
							throw new Error(`godot_workers_precompile_script(${resPath}) failed with code ${rc}`);
						}
					}
				}
				if (httpScript) {
					const loadRc = mod.ccall("godot_workers_load_gdscript", "number", ["string"], [httpScript]);
					if (loadRc !== 0) {
						throw new Error(`godot_workers_load_gdscript failed with code ${loadRc}`);
					}
					httpScriptLoaded = true;
				}
				return mod;
			})();
		}
		return modulePromise;
	}

	return {
		prewarm: initShared,
		getModule: initShared,
		ensureScriptsMounted,
		ensureRngReseeded,
		isHttpScriptLoaded: () => httpScriptLoaded,
	};
}

/**
 * Creates a reusable DurableObject subclass hosting a headless Godot 4 SceneTree,
 * WorkersMultiplayerPeer, and native Cloudflare bindings (CFStorage / CFEnv).
 */
export function createGodotDurableObjectClass(config) {
	const {
		wasmModule,
		createGodotWorkers,
		sharedRuntime = null,
		isolation = "shared",
		scripts = {},
		mainScript = "res://server.gd",
		mainNodeName = "Main",
		roomPrefix = "/room/",
		defaultRoom = "default",
		tickMs = 0,
		idleTimeoutMs = 0,
		hibernation = false,
		onPeerIdentityMethod = "on_peer_authenticated",
		onAlarmMethod = "on_alarm",
		initMethod = null,
		hostCalls = null,
		syncHostCalls = null,
		onInit = null,
		onInitRoom = null,
		onFetch = null,
		onRoomFetch = null,
		onTick = null,
		onPeerConnect = null,
		onBeforePeerDisconnect = null,
		onPeerDisconnect = null,
		onPacket = null,
		shouldKeepTicking = null,
	} = config;

	const initHook = onInit || onInitRoom;
	const fetchHook = onFetch || onRoomFetch;
	const wsPrefix = config.prefix !== undefined ? config.prefix : roomPrefix;
	const defaultName = config.defaultName !== undefined ? config.defaultName : defaultRoom;

	return class GodotDurableObject extends DurableObject {
		constructor(ctx, env) {
			super(ctx, env);
			this.mod = null;
			this.actorId = 0;
			this.useMultiActor = false;
			this.evBuf = 0;
			this.readyPromise = null;
			this.actorName = defaultName;
			this.initMs = 0;
			this.nextPeerId = 2;
			this.peers = new Map();
			this.tickTimer = null;
			this.idleTimer = null;
			this.tickMs = tickMs;
			this.idleTimeoutMs = idleTimeoutMs;
			this.lastStepMs = 0;
			this.state = {};
		}

		get roomName() {
			return this.actorName;
		}

		set roomName(val) {
			this.actorName = val;
		}

		_withSyncHost(fn) {
			const mod = this.mod;
			const prev = mod.onSyncHostCall;
			mod.onSyncHostCall = (reqJson) => handleSyncHostCall(this.ctx, this.env, reqJson, syncHostCalls, this);
			try {
				return fn();
			} finally {
				mod.onSyncHostCall = prev;
			}
		}

		mountFile(resPath, source) {
			mountFileIntoModule(this.mod, resPath, source);
		}

		callNode(nodePath, method, argJson = "") {
			const str = this._withSyncHost(() => {
				const ptr = this.useMultiActor
					? this.mod.ccall(
						"godot_workers_actor_call_node",
						"number",
						["number", "string", "string", "string"],
						[this.actorId, nodePath, method, argJson]
					)
					: this.mod.ccall(
						"godot_workers_call_node",
						"number",
						["string", "string", "string"],
						[nodePath, method, argJson]
					);
				const out = this.mod.UTF8ToString(ptr);
				this.mod._godot_workers_free_str(ptr);
				return out;
			});
			this.drainHostCalls();
			return str;
		}

		drainHostCalls() {
			const mod = this.mod;
			const popFn = this.useMultiActor ? mod?._godot_workers_actor_pop_host_call : mod?._godot_workers_pop_host_call;
			if (!mod || typeof popFn !== "function") {
				return;
			}
			while (true) {
				const ptr = this.useMultiActor
					? mod._godot_workers_actor_pop_host_call(this.actorId)
					: mod._godot_workers_pop_host_call();
				if (!ptr) {
					break;
				}
				const jsonStr = mod.UTF8ToString(ptr);
				mod._godot_workers_free_str(ptr);

				let req;
				try {
					req = JSON.parse(jsonStr);
				} catch (_) {
					continue;
				}

				const callId = Number(req.id);
				const op = String(req.op || "");
				const args = req.args || {};

				const work = executeAsyncHostCall(this.ctx, this.env, op, args, hostCalls, this).then(
					(value) => {
						const payload = JSON.stringify(value === undefined ? null : value);
						this._withSyncHost(() => {
							mod.ccall("godot_workers_resolve_host_call", "number", ["number", "number", "string"], [callId, 1, payload]);
						});
						this.stepAndDrain();
					},
					(err) => {
						const errMsg = String(err?.message || err);
						this._withSyncHost(() => {
							mod.ccall("godot_workers_resolve_host_call", "number", ["number", "number", "string"], [callId, 0, errMsg]);
						});
						this.stepAndDrain();
					}
				);

				if (this.ctx && typeof this.ctx.waitUntil === "function") {
					this.ctx.waitUntil(work);
				}
			}
		}

		ensureReady(name) {
			this._cancelIdleDestroy();
			this.actorName = sanitizeActorName(name, defaultName);
			if (!this.readyPromise) {
				this.readyPromise = this.ctx.blockConcurrencyWhile(async () => {
					const t0 = performance.now();

					let mod = null;
					if (sharedRuntime && isolation !== "per-actor") {
						const sharedMod = await sharedRuntime.getModule();
						sharedRuntime.ensureRngReseeded(sharedMod);
						if (typeof sharedMod._godot_workers_actor_create === "function") {
							mod = sharedMod;
							this.mod = mod;
							this.useMultiActor = true;
							sharedRuntime.ensureScriptsMounted(mod, scripts);
							this.actorId = this._withSyncHost(() =>
								mod.ccall("godot_workers_actor_create", "number", ["string", "string"], [mainScript, mainNodeName])
							);
							if (this.actorId <= 0) {
								throw new Error(`godot_workers_actor_create(${mainScript}) failed with code ${this.actorId}`);
							}
						}
					}

					if (!this.useMultiActor) {
						mod = await instantiateGodotModule(wasmModule, createGodotWorkers);
						mod.onSyncHostCall = (reqJson) => handleSyncHostCall(this.ctx, this.env, reqJson, syncHostCalls, this);

						const initRc = mod._godot_workers_init();
						if (initRc !== 0) {
							throw new Error(`godot_workers_init failed with code ${initRc}`);
						}

						this.mod = mod;

						for (const [resPath, source] of Object.entries(scripts)) {
							this.mountFile(resPath, source);
						}

						const mpRc = mod._godot_workers_mp_start_server();
						if (mpRc !== 0) {
							throw new Error(`godot_workers_mp_start_server failed with code ${mpRc}`);
						}

						const loadRc = mod.ccall(
							"godot_workers_load_node_script",
							"number",
							["string", "string"],
							[mainScript, mainNodeName]
						);
						if (loadRc !== 0) {
							throw new Error(`godot_workers_load_node_script(${mainScript}) failed with code ${loadRc}`);
						}
					}

					this.evBuf = mod._malloc(16);
					this.lastStepMs = performance.now();

					if (initMethod) {
						this.callNode(mainNodeName, initMethod, this.actorName);
					}
					if (initHook) {
						await initHook(this);
					}

					const stepRc = this._withSyncHost(() =>
						this.useMultiActor
							? mod._godot_workers_actor_step(this.actorId, 0.0)
							: mod._godot_workers_step(0.0)
					);
					if (stepRc < 0) {
						throw new Error(`initial godot_workers_step failed with code ${stepRc}`);
					}
					this.drainOutbox();
					this.drainHostCalls();

					this.initMs = Number((performance.now() - t0).toFixed(1));
					console.log(`[GodotDO:${this.actorName}] initialized in ${this.initMs}ms (${this.useMultiActor ? `shared actor #${this.actorId}` : "dedicated"})`);

					// If woken from Cloudflare WebSocket Hibernation, nudge any pre-hibernation sockets
					// to reconnect cleanly so SceneMultiplayer's node-path cache stays in sync.
					if (hibernation && typeof this.ctx.getWebSockets === "function") {
						for (const ws of this.ctx.getWebSockets()) {
							const meta = typeof ws.deserializeAttachment === "function" ? ws.deserializeAttachment() : null;
							const pid = Number(meta?.peerId || 0);
							if (!pid || !this.peers.has(pid)) {
								try {
									ws.close(1012, "Hibernation resume");
								} catch (_) {
									// Socket may already be closed
								}
							}
						}
					}
				});
			}
			return this.readyPromise;
		}

		drainOutbox() {
			const mod = this.mod;
			const evBuf = this.evBuf;
			const kOff = evBuf >> 2;
			const pOff = (evBuf + 4) >> 2;
			const ptrOff = (evBuf + 8) >> 2;
			const lenOff = (evBuf + 12) >> 2;

			while (
				(this.useMultiActor
					? mod._godot_workers_actor_pop_event(this.actorId, evBuf, evBuf + 4, evBuf + 8, evBuf + 12)
					: mod._godot_workers_pop_event(evBuf, evBuf + 4, evBuf + 8, evBuf + 12)) === 1
			) {
				const heap32 = mod.HEAP32;
				const heapu8 = mod.HEAPU8;
				const kind = heap32[kOff];
				const peerId = heap32[pOff];
				const ptr = heap32[ptrOff] >>> 0;
				const len = heap32[lenOff];

				const ws = this.peers.get(peerId);
				if (!ws) {
					continue;
				}

				if (kind === 0) {
					const copy = heapu8.slice(ptr, ptr + len);
					try {
						ws.send(copy);
					} catch (err) {
						console.error(`[GodotDO] ws.send failed for peer ${peerId}:`, err);
					}
				} else if (kind === 1) {
					this.peers.delete(peerId);
					try {
						ws.close(1000, "Disconnected by server");
					} catch (_) {
						// Socket may already be closed
					}
				}
			}
		}

		stepAndDrain() {
			const now = performance.now();
			const dt = Math.min(Math.max((now - this.lastStepMs) / 1000, 0), 0.1);
			this.lastStepMs = now;
			const rc = this._withSyncHost(() =>
				this.useMultiActor
					? this.mod._godot_workers_actor_step(this.actorId, dt)
					: this.mod._godot_workers_step(dt)
			);
			if (rc < 0) {
				throw new Error(`godot_workers_step failed with code ${rc}`);
			}
			this.drainOutbox();
			this.drainHostCalls();
		}

		ensureTicker() {
			if (this.tickMs <= 0) {
				return;
			}
			const active = this.peers.size > 0 || (shouldKeepTicking ? shouldKeepTicking(this) : false);
			if (!this.tickTimer && active) {
				this.lastStepMs = performance.now();
				this.tickTimer = setInterval(() => {
					this.stepAndDrain();
					if (onTick) {
						onTick(this);
					}
				}, this.tickMs);
			}
		}

		maybeStopTicker() {
			const active = this.peers.size > 0 || (shouldKeepTicking ? shouldKeepTicking(this) : false);
			if (!active && this.tickTimer) {
				clearInterval(this.tickTimer);
				this.tickTimer = null;
			}
			if (!active) {
				this._scheduleIdleDestroy();
			}
		}

		_cancelIdleDestroy() {
			if (this.idleTimer) {
				clearTimeout(this.idleTimer);
				this.idleTimer = null;
			}
		}

		_scheduleIdleDestroy() {
			if (this.idleTimeoutMs <= 0 || this.idleTimer || !this.mod) {
				return;
			}
			this.idleTimer = setTimeout(() => {
				this.idleTimer = null;
				const active = this.peers.size > 0 || (shouldKeepTicking ? shouldKeepTicking(this) : false);
				if (!active) {
					this.destroy();
				}
			}, this.idleTimeoutMs);
		}

		destroy() {
			this._cancelIdleDestroy();
			if (this.tickTimer) {
				clearInterval(this.tickTimer);
				this.tickTimer = null;
			}
			if (this.mod) {
				if (this.useMultiActor && this.actorId > 0 && typeof this.mod._godot_workers_actor_destroy === "function") {
					this.mod._godot_workers_actor_destroy(this.actorId);
				}
				if (this.evBuf) {
					this.mod._free(this.evBuf);
					this.evBuf = 0;
				}
			}
			this.actorId = 0;
			this.useMultiActor = false;
			this.mod = null;
			this.readyPromise = null;
		}

		async alarm() {
			await this.ensureReady(this.roomName);
			if (onAlarmMethod) {
				this.callNode(mainNodeName, onAlarmMethod, "");
			}
			this.stepAndDrain();
		}

		async _handleIncomingBytes(peerId, data) {
			let bytes;
			if (data instanceof ArrayBuffer) {
				bytes = new Uint8Array(data);
			} else if (ArrayBuffer.isView(data)) {
				bytes = new Uint8Array(data.buffer, data.byteOffset, data.byteLength);
			} else {
				return;
			}

			const mod = this.mod;
			const ptr = mod._malloc(bytes.length);
			if (!ptr && bytes.length > 0) {
				throw new Error("Failed to allocate buffer for incoming packet");
			}
			try {
				mod.HEAPU8.set(bytes, ptr);
				const rc = this.useMultiActor
					? mod._godot_workers_actor_peer_packet(this.actorId, peerId, ptr, bytes.length)
					: mod._godot_workers_peer_packet(peerId, ptr, bytes.length);
				if (rc !== 0) {
					throw new Error(`godot_workers_peer_packet failed with code ${rc}`);
				}
			} finally {
				mod._free(ptr);
			}
			this.stepAndDrain();
			if (onPacket) {
				await onPacket(this, peerId);
			}
		}

		_handlePeerDisconnect(peerId) {
			if (!this.peers.delete(peerId)) {
				return;
			}
			if (onBeforePeerDisconnect) {
				onBeforePeerDisconnect(this, peerId);
			}
			if (this.mod) {
				if (this.useMultiActor) {
					this.mod._godot_workers_actor_peer_disconnect(this.actorId, peerId);
				} else {
					this.mod._godot_workers_peer_disconnect(peerId);
				}
				this.stepAndDrain();
			}
			if (onPeerDisconnect) {
				onPeerDisconnect(this, peerId);
			}
			this.maybeStopTicker();
		}

		async webSocketMessage(ws, message) {
			const meta = typeof ws.deserializeAttachment === "function" ? ws.deserializeAttachment() : null;
			const peerId = Number(meta?.peerId || 0);
			if (!this.mod || !peerId || !this.peers.has(peerId)) {
				// Woke from hibernation: ask client to reconnect cleanly for a fresh SceneMultiplayer session
				try {
					ws.close(1012, "Hibernation resume");
				} catch (_) {
					// Already closed
				}
				return;
			}
			await this._handleIncomingBytes(peerId, message);
		}

		async webSocketClose(ws) {
			const meta = typeof ws.deserializeAttachment === "function" ? ws.deserializeAttachment() : null;
			const peerId = Number(meta?.peerId || 0);
			if (peerId) {
				this._handlePeerDisconnect(peerId);
			}
		}

		async webSocketError(ws) {
			const meta = typeof ws.deserializeAttachment === "function" ? ws.deserializeAttachment() : null;
			const peerId = Number(meta?.peerId || 0);
			if (peerId) {
				this._handlePeerDisconnect(peerId);
			}
		}

		async fetch(request) {
			const url = new URL(request.url);

			if (wsPrefix && url.pathname.startsWith(wsPrefix)) {
				const upgrade = request.headers.get("Upgrade");
				if (upgrade && upgrade.toLowerCase() === "websocket") {
					await this.ensureReady(extractRoomName(url.pathname, wsPrefix, defaultName));

					const pair = new WebSocketPair();
					const [client, server] = Object.values(pair);

					const peerId = this.nextPeerId++;
					const identityHeader = request.headers.get("X-Godot-Identity");
					let identity = null;
					if (identityHeader) {
						try {
							identity = JSON.parse(identityHeader);
						} catch (_) {
							identity = null;
						}
					}

					const useHibernation = hibernation && typeof this.ctx.acceptWebSocket === "function";
					if (useHibernation) {
						this.ctx.acceptWebSocket(server);
						if (typeof server.serializeAttachment === "function") {
							server.serializeAttachment({ peerId, identity, roomName: this.roomName });
						}
						this.peers.set(peerId, server);
					} else {
						server.accept();
						this.peers.set(peerId, server);

						server.addEventListener("message", (event) => {
							this._handleIncomingBytes(peerId, event.data);
						});
						const onDisconnect = () => this._handlePeerDisconnect(peerId);
						server.addEventListener("close", onDisconnect);
						server.addEventListener("error", onDisconnect);
					}

					this.ensureTicker();
					if (this.useMultiActor) {
						this.mod._godot_workers_actor_peer_connect(this.actorId, peerId);
					} else {
						this.mod._godot_workers_peer_connect(peerId);
					}
					if (identity !== null && onPeerIdentityMethod) {
						this.callNode(mainNodeName, onPeerIdentityMethod, JSON.stringify({ peer_id: peerId, identity }));
					}
					this.stepAndDrain();
					if (onPeerConnect) {
						onPeerConnect(this, peerId, identity);
					}

					return new Response(null, { status: 101, webSocket: client });
				}
			}

			if (fetchHook) {
				const customRes = await fetchHook(this, request, url);
				if (customRes) {
					return customRes;
				}
			}

			// Optional GDScript HTTP handler on the Durable Object (func on_http_fetch(req_json) -> json)
			if (config.httpMethod) {
				const nameHint = wsPrefix && url.pathname.startsWith(wsPrefix)
					? extractRoomName(url.pathname, wsPrefix, defaultName)
					: defaultName;
				await this.ensureReady(nameHint);
				const body = request.method !== "GET" && request.method !== "HEAD" ? await request.text() : "";
				const headers = Object.fromEntries(request.headers.entries());
				const resStr = this.callNode(
					mainNodeName,
					config.httpMethod,
					JSON.stringify({ method: request.method, url: request.url, path: url.pathname, headers, body })
				);
				this.stepAndDrain();
				try {
					const parsed = JSON.parse(resStr);
					if (parsed && typeof parsed === "object" && ("body" in parsed || "status" in parsed)) {
						return new Response(typeof parsed.body === "string" ? parsed.body : JSON.stringify(parsed.body ?? ""), {
							status: parsed.status ?? 200,
							headers: parsed.headers ?? { "content-type": "application/json; charset=utf-8" },
						});
					}
				} catch (_) {
					// Return raw string
				}
				return new Response(resStr, { headers: { "content-type": "application/json; charset=utf-8" } });
			}

			return new Response("Not Found", { status: 404 });
		}
	};
}

export const createGodotRoomClass = createGodotDurableObjectClass;
