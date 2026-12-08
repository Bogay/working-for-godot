import test from "node:test";
import assert from "node:assert/strict";
import module from "node:module";

module.registerHooks({
	resolve(specifier, context, nextResolve) {
		if (specifier === "cloudflare:workers") {
			return { url: "data:text/javascript,export class DurableObject { constructor(ctx, env) { this.ctx = ctx; this.env = env; } }", shortCircuit: true };
		}
		return nextResolve(specifier, context);
	},
});

const runtimeExports = await import("../src/index.js");
const { defineGodotWorker, authPresets, signJwt } = runtimeExports;

function createMockFetchWasm(handler) {
	const strings = new Map();
	let nextPtr = 100;

	function allocStr(s) {
		const ptr = nextPtr++;
		strings.set(ptr, s);
		return ptr;
	}

	const mod = {
		_godot_workers_init: () => 0,
		_godot_workers_reseed_rng: () => {},
		_godot_workers_free_str: (ptr) => strings.delete(ptr),
		UTF8ToString: (ptr) => strings.get(ptr) || "",
		ccall(name, _ret, _argTypes, args) {
			if (name === "godot_workers_load_gdscript") {
				return 0;
			}
			if (name === "godot_workers_call_fetch") {
				const [method, url, body] = args;
				const result = handler({ method, url, body });
				return allocStr(JSON.stringify(result));
			}
			return 0;
		},
	};

	return {
		wasmModule: {},
		createGodotWorkers: async () => mod,
	};
}

test("Room backwards-compat exports are removed from runtime/src/index.js", () => {
	assert.equal("createGodotRoomClass" in runtimeExports, false);
	assert.equal("sanitizeRoomName" in runtimeExports, false);
	assert.equal("extractRoomName" in runtimeExports, false);
	assert.equal(typeof runtimeExports.createGodotDurableObjectClass, "function");
	assert.equal(typeof runtimeExports.sanitizeActorName, "function");
	assert.equal(typeof runtimeExports.extractActorName, "function");
});

test("defineGodotWorker httpRouter executes direct responses and actor/asset/next directives", async () => {
	const seenCalls = [];
	const mockWasm = createMockFetchWasm(({ method, url, body }) => {
		seenCalls.push({ method, url, body });
		const parsed = new URL(url);

		if (method === "GET" && parsed.pathname === "/api/health") {
			return {
				status: 200,
				headers: { "content-type": "application/json; charset=utf-8" },
				body: JSON.stringify({ ok: true, router: "gdscript" }),
			};
		}
		if (method === "WS" && parsed.pathname.startsWith("/actor/")) {
			const id = parsed.pathname.slice("/actor/".length);
			return {
				status: 200,
				headers: { "x-wfg-directive": "actor" },
				body: JSON.stringify({ binding: "GODOT_ACTOR", name: id, auth: "default" }),
			};
		}
		if (parsed.pathname.startsWith("/api/actor/")) {
			const parts = parsed.pathname.slice("/api/actor/".length).split("/");
			const id = parts[0];
			const rest = "/" + parts.slice(1).join("/");
			return {
				status: 200,
				headers: { "x-wfg-directive": "actor" },
				body: JSON.stringify({
					binding: "GODOT_ACTOR",
					name: id,
					auth: "none",
					rewrite_path: rest,
				}),
			};
		}
		if (parsed.pathname === "/js-hook") {
			return {
				status: 200,
				headers: { "x-wfg-directive": "next" },
				body: "{}",
			};
		}
		return {
			status: 200,
			headers: { "x-wfg-directive": "asset" },
			body: JSON.stringify({ indexPath: "/index.html", excludePrefixes: ["/api/"] }),
		};
	});

	const JWT_SECRET = "test-secret-key";
	const { GodotActor, worker, ready } = defineGodotWorker({
		...mockWasm,
		httpScript: "# mock worker.gd",
		httpRouter: true,
		auth: authPresets.jwt({ secretEnv: "JWT_SECRET", queryParam: "token" }),
		onHttpFetch(request) {
			if (new URL(request.url).pathname === "/js-hook") {
				return new Response("handled-by-js", { status: 200 });
			}
			return null;
		},
	});
	await ready;

	assert.ok(GodotActor, "returns GodotActor");

	const forwarded = [];
	const mockEnv = {
		JWT_SECRET,
		GODOT_ACTOR: {
			idFromName: (name) => `id:${name}`,
			get: (id) => ({
				async fetch(req) {
					forwarded.push({
						id,
						url: req.url,
						method: req.method,
						identity: req.headers.get("X-Godot-Identity"),
					});
					return Response.json({ actorId: id, path: new URL(req.url).pathname });
				},
			}),
		},
		ASSETS: {
			async fetch(req) {
				return new Response(`asset:${new URL(req.url).pathname}`, { status: 200 });
			},
		},
	};

	// 1. Direct GDScript JSON response
	const healthRes = await worker.fetch(new Request("https://example.com/api/health"), mockEnv, {});
	assert.equal(healthRes.status, 200);
	assert.deepEqual(await healthRes.json(), { ok: true, router: "gdscript" });

	// 2. WebSocket Upgrade -> passed as method "WS", auth enforced, forwarded with X-Godot-Identity
	const unauthWs = await worker.fetch(
		new Request("https://example.com/actor/arena-1", { headers: { Upgrade: "websocket" } }),
		mockEnv,
		{}
	);
	assert.equal(unauthWs.status, 401);
	assert.equal(seenCalls.at(-1).method, "WS");

	const token = await signJwt({ sub: "alice" }, JWT_SECRET, 60);
	const authWs = await worker.fetch(
		new Request(`https://example.com/actor/arena-1?token=${token}`, { headers: { Upgrade: "websocket" } }),
		mockEnv,
		{}
	);
	assert.equal(authWs.status, 200);
	assert.equal(forwarded.at(-1).id, "id:arena-1");
	assert.equal(JSON.parse(forwarded.at(-1).identity).sub, "alice");

	// 3. Actor directive with path rewrite & auth: "none"
	const rewriteRes = await worker.fetch(
		new Request("https://example.com/api/actor/arena-2/bots/spawn?count=2", { method: "POST", body: "{}" }),
		mockEnv,
		{}
	);
	assert.equal(rewriteRes.status, 200);
	assert.deepEqual(await rewriteRes.json(), { actorId: "id:arena-2", path: "/bots/spawn" });
	assert.equal(new URL(forwarded.at(-1).url).search, "?count=2");

	// 4. "next" directive falls through to JS onHttpFetch
	const nextRes = await worker.fetch(new Request("https://example.com/js-hook"), mockEnv, {});
	assert.equal(await nextRes.text(), "handled-by-js");

	// 5. "asset" directive serves SPA index.html
	const spaRes = await worker.fetch(new Request("https://example.com/dashboard/overview"), mockEnv, {});
	assert.equal(await spaRes.text(), "asset:/index.html");
});

test("defineGodotWorker uses godot_workers_call_fetch_ex with headers and drains async host calls", async () => {
	const strings = new Map();
	let nextPtr = 100;
	const allocStr = (s) => {
		const ptr = nextPtr++;
		strings.set(ptr, s);
		return ptr;
	};

	const seenHeaders = [];
	const resolvedCalls = [];
	const outgoing = [];
	const kvWrites = [];

	const mod = {
		_godot_workers_init: () => 0,
		_godot_workers_reseed_rng: () => {},
		_godot_workers_call_fetch_ex: () => 0,
		_godot_workers_free_str: (ptr) => strings.delete(ptr),
		_godot_workers_poll_host_call: () => (outgoing.length > 0 ? allocStr(outgoing.shift()) : 0),
		UTF8ToString: (ptr) => strings.get(ptr) || "",
		ccall(name, _ret, _argTypes, args) {
			if (name === "godot_workers_load_gdscript") return 0;
			if (name === "godot_workers_call_fetch_ex") {
				const [_method, _url, _body, headersJson] = args;
				seenHeaders.push(JSON.parse(headersJson));
				outgoing.push(JSON.stringify({ id: 7, op: "kv.put", args: { binding: "AUDIT_KV", key: "last", value: "ok" } }));
				return allocStr(JSON.stringify({ status: 200, headers: {}, body: "logged" }));
			}
			if (name === "godot_workers_resolve_host_call") {
				resolvedCalls.push({ id: args[0], ok: args[1], payload: args[2] });
				return 0;
			}
			return 0;
		},
	};

	const { worker, ready } = defineGodotWorker({
		wasmModule: {},
		createGodotWorkers: async () => mod,
		httpScript: "# mock",
		httpRouter: true,
	});
	await ready;

	const pending = [];
	const mockCtx = { waitUntil: (p) => pending.push(p) };
	const mockEnv = {
		AUDIT_KV: {
			async put(k, v) {
				kvWrites.push([k, v]);
			},
		},
	};

	const res = await worker.fetch(
		new Request("https://example.com/audit", { headers: { "X-Client": "godot", Accept: "application/json" } }),
		mockEnv,
		mockCtx
	);
	await Promise.all(pending);

	assert.equal(await res.text(), "logged");
	assert.equal(seenHeaders[0]["x-client"], "godot");
	assert.equal(seenHeaders[0]["accept"], "application/json");
	assert.deepEqual(kvWrites, [["last", "ok"]]);
	assert.equal(resolvedCalls.length, 1);
	assert.equal(resolvedCalls[0].id, 7);
	assert.equal(resolvedCalls[0].ok, 1);
});
