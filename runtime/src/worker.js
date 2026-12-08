import { authPresets } from "./auth.js";
import { executeAsyncHostCall, handleSyncHostCall } from "./host_bridge.js";
import {
	createGodotDurableObjectClass,
	createSharedGodotRuntime,
	extractActorName,
	instantiateGodotModule,
	sanitizeActorName,
} from "./durable_object.js";

const DIRECTIVE_HEADER = "x-wfg-directive";

/**
 * Declarative entry point for a Godot 4 + Cloudflare Workers app.
 *
 * Supports:
 *  - Multi-DO: `durableObjects: { ChatActor: { binding, prefix, scripts, mainScript, ... }, ... }`
 *  - Single-DO shorthand: `scripts, mainScript, actorBinding, actorPrefix, defaultActor`
 *  - GDScript-first Hono-style routing: `httpScript, httpRouter: true` (executes `x-wfg-directive`
 *    responses from `WfgRouter` + `WfgWorkersAdapter` for Actor forwarding & static assets)
 *
 * Returns `{ durableObjects, GodotActor, worker, ready }` ready to re-export from src/index.js.
 */
export function defineGodotWorker(config) {
	const {
		wasmModule,
		createGodotWorkers,
		httpScript = null,
		httpRouter = false,
		isolation = "shared",
		prewarm = true,
		hostCalls = null,
		syncHostCalls = null,
		actorBinding = "GODOT_ACTOR",
		actorPrefix = "/actor/",
		defaultActor = "default",
		auth = authPresets.none(),
		authMap = null,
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
	}
	if (config.scripts) {
		Object.assign(allScripts, config.scripts);
	}
	if (config.mainScript && (!durableObjectSpecs || Object.keys(durableObjectSpecs).length === 0)) {
		precompileScripts.push(config.mainScript);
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
		const GodotActor = createGodotDurableObjectClass({
			sharedRuntime,
			isolation,
			...config,
		});
		durableObjects.GodotActor = GodotActor;
		if (actorPrefix) {
			routes.push({
				className: "GodotActor",
				binding: actorBinding,
				prefix: actorPrefix,
				defaultName: defaultActor,
				auth,
			});
		}
	}

	const primaryDoClass = durableObjects.GodotActor || Object.values(durableObjects)[0] || null;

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

	function getActorStub(env, actorName) {
		return getDurableObjectStub(env, actorBinding, actorName, defaultActor);
	}

	function resolveAuthVerifier(authName) {
		if (authName === "none" || authName === false) {
			return authPresets.none();
		}
		if (typeof authName === "string" && authMap && authMap[authName]) {
			return authMap[authName];
		}
		return auth;
	}

	async function forwardToActor(request, env, { binding, name, defaultName = defaultActor, auth: authKey, rewrite_path }) {
		const verifier = resolveAuthVerifier(authKey);
		const authRes = await verifier.verify(request, env);
		if (!authRes.ok) {
			return new Response(authRes.error || "Unauthorized", { status: authRes.status ?? 401 });
		}

		const targetBinding = binding || actorBinding;
		const stub = getDurableObjectStub(env, targetBinding, name, defaultName);

		let forwardReq = request;
		const needsRewrite = typeof rewrite_path === "string" && rewrite_path.length > 0;
		const hasIdentity = authRes.identity !== null && authRes.identity !== undefined;

		if (needsRewrite || hasIdentity) {
			const headers = new Headers(request.headers);
			if (hasIdentity) {
				headers.set("X-Godot-Identity", JSON.stringify(authRes.identity));
			}
			if (needsRewrite) {
				const rewrittenUrl = new URL(request.url);
				rewrittenUrl.pathname = rewrite_path.startsWith("/") ? rewrite_path : `/${rewrite_path}`;
				forwardReq = new Request(rewrittenUrl.toString(), new Request(request, { headers }));
			} else {
				forwardReq = new Request(request, { headers });
			}
		}

		return stub.fetch(forwardReq);
	}

	function tryServeSpaFallback(request, env, url, cfg) {
		if (!cfg || !env?.ASSETS || request.method !== "GET") {
			return null;
		}
		const prefix = cfg.prefix || "/";
		const excludePrefixes = cfg.excludePrefixes || ["/api/"];
		const excluded = excludePrefixes.some((ex) => url.pathname.startsWith(ex));
		if (!excluded && url.pathname.startsWith(prefix) && !url.pathname.split("/").pop().includes(".")) {
			const indexUrl = new URL(cfg.indexPath || "/index.html", url.origin);
			return env.ASSETS.fetch(new Request(indexUrl, request));
		}
		return null;
	}

	function drainHttpHostCalls(mod, env, ctx) {
		if (!mod || typeof mod._godot_workers_poll_host_call !== "function") {
			return;
		}
		for (let i = 0; i < 64; i++) {
			const ptr = mod._godot_workers_poll_host_call();
			if (!ptr) {
				break;
			}
			const reqJson = mod.UTF8ToString(ptr);
			mod._godot_workers_free_str(ptr);
			if (!reqJson) {
				break;
			}
			let parsed;
			try {
				parsed = JSON.parse(reqJson);
			} catch (_) {
				continue;
			}
			const callId = Number(parsed?.id || 0);
			const op = String(parsed?.op || "");
			const args = parsed?.args || {};
			if (!callId || !op) {
				continue;
			}
			const work = executeAsyncHostCall(null, env, op, args, hostCalls, null).then(
				(value) => {
					const payload = JSON.stringify(value === undefined ? null : value);
					mod.ccall("godot_workers_resolve_host_call", "number", ["number", "number", "string"], [callId, 1, payload]);
					drainHttpHostCalls(mod, env, ctx);
				},
				(err) => {
					const errMsg = String(err?.message || err);
					mod.ccall("godot_workers_resolve_host_call", "number", ["number", "number", "string"], [callId, 0, errMsg]);
					drainHttpHostCalls(mod, env, ctx);
				}
			);
			if (typeof ctx?.waitUntil === "function") {
				ctx.waitUntil(work);
			}
		}
	}

	async function invokeGdscriptFetch(request, env, ctx, url) {
		const mod = await getHttpRuntime(env);
		if (!mod) {
			return null;
		}

		const upgrade = request.headers.get("Upgrade");
		const isWs = Boolean(upgrade && upgrade.toLowerCase() === "websocket");
		const effectiveMethod = isWs ? "WS" : request.method;
		const body = !isWs && request.method !== "GET" && request.method !== "HEAD" ? await request.clone().text() : "";
		const reqHeaders = Object.fromEntries(request.headers.entries());

		const ptr = typeof mod._godot_workers_call_fetch_ex === "function"
			? mod.ccall(
				"godot_workers_call_fetch_ex",
				"number",
				["string", "string", "string", "string"],
				[effectiveMethod, request.url, body, JSON.stringify(reqHeaders)]
			)
			: mod.ccall(
				"godot_workers_call_fetch",
				"number",
				["string", "string", "string"],
				[effectiveMethod, request.url, body]
			);
		const jsonStr = mod.UTF8ToString(ptr);
		mod._godot_workers_free_str(ptr);
		drainHttpHostCalls(mod, env, ctx);

		const result = JSON.parse(jsonStr);
		const rawHeaders = result.headers ?? {};
		const directive = rawHeaders[DIRECTIVE_HEADER] ?? rawHeaders["X-Wfg-Directive"] ?? null;

		if (directive === "next") {
			return null;
		}
		if (directive === "actor") {
			const meta = result.body ? JSON.parse(result.body) : {};
			return forwardToActor(request, env, meta);
		}
		if (directive === "asset") {
			const meta = result.body ? JSON.parse(result.body) : {};
			const assetRes = tryServeSpaFallback(request, env, url, meta);
			return assetRes || new Response("Not Found", { status: 404 });
		}

		return new Response(result.body ?? "", {
			status: result.status ?? 200,
			headers: rawHeaders,
		});
	}

	const helpers = {
		sanitizeActorName: (raw) => sanitizeActorName(raw, defaultActor),
		extractActorName: (pathname, prefix) => extractActorName(pathname, prefix, defaultActor),
		getActorStub,
		getDurableObjectStub,
		verifyAuth: (request, env) => auth.verify(request, env),
	};

	const worker = {
		async fetch(request, env, ctx) {
			const url = new URL(request.url);

			if (httpRouter && httpScript) {
				const routedRes = await invokeGdscriptFetch(request, env, ctx, url);
				if (routedRes) {
					return routedRes;
				}
			}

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

			const spaRes = tryServeSpaFallback(request, env, url, spaFallback);
			if (spaRes) {
				return spaRes;
			}

			if (!httpRouter) {
				const gdRes = await invokeGdscriptFetch(request, env, ctx, url);
				if (gdRes) {
					return gdRes;
				}
			}

			return new Response("Not Found", { status: 404 });
		},
	};

	return { durableObjects, GodotActor: primaryDoClass, worker, ready };
}
