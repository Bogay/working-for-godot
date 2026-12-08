import { authPresets } from "./auth.js";
import { handleSyncHostCall } from "./host_bridge.js";
import {
	createGodotDurableObjectClass,
	createSharedGodotRuntime,
	extractActorName,
	instantiateGodotModule,
	sanitizeActorName,
} from "./durable_object.js";

/**
 * Vite-style declarative entry point for a Godot 4 + Cloudflare Workers app.
 *
 * Supports both:
 *  - Multi-DO: `durableObjects: { ChatRoom: { binding, prefix, scripts, mainScript, ... }, ... }`
 *  - Single-DO shorthand: `scripts, mainScript, roomBinding, roomPrefix, defaultRoom`
 *
 * Returns `{ durableObjects, GodotRoom, worker }` ready to re-export from src/index.js.
 */
export function defineGodotWorker(config) {
	const {
		wasmModule,
		createGodotWorkers,
		httpScript = null,
		isolation = "shared",
		prewarm = true,
		hostCalls = null,
		syncHostCalls = null,
		roomBinding = "GODOT_ROOM",
		roomPrefix = "/room/",
		defaultRoom = "default",
		auth = authPresets.none(),
		onHttpFetch = null,
		spaFallback = null,
		durableObjects: durableObjectSpecs = null,
	} = config;

	const allScripts = {};
	const precompileScripts = [];
	if (durableObjectSpecs && Object.keys(durableObjectSpecs).length > 0) {
		for (const spec of Object.values(durableObjectSpecs)) {
			if (spec?.scripts) {
				Object.assign(allScripts, spec.scripts);
			}
			if (spec?.mainScript) {
				precompileScripts.push(spec.mainScript);
			}
		}
	} else {
		if (config.scripts) {
			Object.assign(allScripts, config.scripts);
		}
		if (config.mainScript) {
			precompileScripts.push(config.mainScript);
		}
	}

	const sharedRuntime =
		isolation !== "per-actor" && wasmModule && createGodotWorkers
			? createSharedGodotRuntime({
				wasmModule,
				createGodotWorkers,
				scripts: allScripts,
				precompileScripts,
				httpScript,
			})
			: null;

	const ready = sharedRuntime && prewarm ? sharedRuntime.prewarm() : Promise.resolve(null);

	const durableObjects = {};
	const routes = [];

	if (durableObjectSpecs && Object.keys(durableObjectSpecs).length > 0) {
		for (const [className, spec] of Object.entries(durableObjectSpecs)) {
			const merged = {
				wasmModule,
				createGodotWorkers,
				sharedRuntime,
				isolation,
				hostCalls: spec.hostCalls ? { ...(hostCalls || {}), ...spec.hostCalls } : hostCalls,
				syncHostCalls: spec.syncHostCalls ? { ...(syncHostCalls || {}), ...spec.syncHostCalls } : syncHostCalls,
				...spec,
			};
			if (spec.hostCalls && hostCalls) {
				merged.hostCalls = { ...hostCalls, ...spec.hostCalls };
			}
			if (spec.syncHostCalls && syncHostCalls) {
				merged.syncHostCalls = { ...syncHostCalls, ...spec.syncHostCalls };
			}
			durableObjects[className] = createGodotDurableObjectClass(merged);
			const prefix = spec.prefix ?? null;
			const binding = spec.binding || className.toUpperCase();
			const fallbackName = spec.defaultName || "default";
			const routeAuth = spec.auth || auth;
			if (prefix) {
				routes.push({ className, binding, prefix, defaultName: fallbackName, auth: routeAuth });
			}
		}
	} else {
		const GodotRoom = createGodotDurableObjectClass({
			sharedRuntime,
			isolation,
			...config,
		});
		durableObjects.GodotRoom = GodotRoom;
		if (roomPrefix) {
			routes.push({
				className: "GodotRoom",
				binding: roomBinding,
				prefix: roomPrefix,
				defaultName: defaultRoom,
				auth,
			});
		}
	}

	const primaryDoClass = durableObjects.GodotRoom || Object.values(durableObjects)[0] || null;

	let httpRuntimePromise = null;
	async function getHttpRuntime(env) {
		if (!httpScript) {
			return null;
		}
		if (sharedRuntime) {
			const mod = await sharedRuntime.getModule();
			sharedRuntime.ensureRngReseeded(mod);
			mod.onSyncHostCall = (reqJson) => handleSyncHostCall(null, env, reqJson, syncHostCalls, null);
			return mod;
		}
		if (!httpRuntimePromise) {
			httpRuntimePromise = (async () => {
				const mod = await instantiateGodotModule(wasmModule, createGodotWorkers);
				const initRc = mod._godot_workers_init();
				if (initRc !== 0) {
					throw new Error(`godot_workers_init failed with code ${initRc}`);
				}
				const loadRc = mod.ccall("godot_workers_load_gdscript", "number", ["string"], [httpScript]);
				if (loadRc !== 0) {
					throw new Error(`godot_workers_load_gdscript failed with code ${loadRc}`);
				}
				return mod;
			})();
		}
		const mod = await httpRuntimePromise;
		mod.onSyncHostCall = (reqJson) => handleSyncHostCall(null, env, reqJson, syncHostCalls, null);
		return mod;
	}

	function getDurableObjectStub(env, bindingName, name, fallback = "default") {
		const clean = sanitizeActorName(name, fallback);
		const binding = env[bindingName];
		const id = binding.idFromName(clean);
		return binding.get(id);
	}

	function getRoomStub(env, roomName) {
		return getDurableObjectStub(env, roomBinding, roomName, defaultRoom);
	}

	const helpers = {
		sanitizeActorName: (raw) => sanitizeActorName(raw, defaultRoom),
		extractActorName: (pathname, prefix) => extractActorName(pathname, prefix, defaultRoom),
		sanitizeRoomName: (raw) => sanitizeActorName(raw, defaultRoom),
		extractRoomName: (pathname, prefix) => extractActorName(pathname, prefix, defaultRoom),
		getActorStub: getRoomStub,
		getRoomStub,
		getDurableObjectStub,
		verifyAuth: (request, env) => auth.verify(request, env),
	};

	const worker = {
		async fetch(request, env, ctx) {
			const url = new URL(request.url);

			if (onHttpFetch) {
				const customRes = await onHttpFetch(request, env, ctx, helpers);
				if (customRes) {
					return customRes;
				}
			}

			for (const route of routes) {
				if (url.pathname.startsWith(route.prefix)) {
					const authRes = await route.auth.verify(request, env);
					if (!authRes.ok) {
						return new Response(authRes.error || "Unauthorized", { status: authRes.status ?? 401 });
					}

					const actorName = extractActorName(url.pathname, route.prefix, route.defaultName);
					const stub = getDurableObjectStub(env, route.binding, actorName, route.defaultName);
					if (authRes.identity !== null && authRes.identity !== undefined) {
						const headers = new Headers(request.headers);
						headers.set("X-Godot-Identity", JSON.stringify(authRes.identity));
						return stub.fetch(new Request(request, { headers }));
					}
					return stub.fetch(request);
				}
			}

			if (spaFallback && env.ASSETS && request.method === "GET") {
				const prefix = spaFallback.prefix || "/";
				const excludePrefixes = spaFallback.excludePrefixes || ["/api/"];
				const excluded = excludePrefixes.some((ex) => url.pathname.startsWith(ex));
				if (!excluded && url.pathname.startsWith(prefix) && !url.pathname.split("/").pop().includes(".")) {
					const indexUrl = new URL(spaFallback.indexPath || "/index.html", url.origin);
					return env.ASSETS.fetch(new Request(indexUrl, request));
				}
			}

			const mod = await getHttpRuntime(env);
			if (!mod) {
				return new Response("Not Found", { status: 404 });
			}

			const body = request.method !== "GET" && request.method !== "HEAD" ? await request.text() : "";
			const ptr = mod.ccall(
				"godot_workers_call_fetch",
				"number",
				["string", "string", "string"],
				[request.method, request.url, body]
			);
			const jsonStr = mod.UTF8ToString(ptr);
			mod._godot_workers_free_str(ptr);

			const result = JSON.parse(jsonStr);
			return new Response(result.body ?? "", {
				status: result.status ?? 200,
				headers: result.headers ?? {},
			});
		},
	};

	return { durableObjects, GodotActor: primaryDoClass, GodotRoom: primaryDoClass, worker, ready };
}
