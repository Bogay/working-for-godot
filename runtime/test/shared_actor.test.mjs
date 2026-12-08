import test from "node:test";
import assert from "node:assert/strict";
import module from "node:module";

// Stub `cloudflare:workers` DurableObject base class for Node.js unit testing.
module.registerHooks({
	resolve(specifier, context, nextResolve) {
		if (specifier === "cloudflare:workers") {
			return { url: "data:text/javascript,export class DurableObject { constructor(ctx, env) { this.ctx = ctx; this.env = env; } }", shortCircuit: true };
		}
		return nextResolve(specifier, context);
	},
});

const { createSharedGodotRuntime, createGodotDurableObjectClass } = await import("../src/durable_object.js");

function createMockEmscriptenFactory({ multiActor = true } = {}) {
	let instantiateCount = 0;
	let initCount = 0;
	let reseedCount = 0;
	const destroyedActors = [];
	const freedPtrs = [];
	const mounted = [];
	const precompiled = [];
	let httpLoaded = null;
	let nextActorId = 1;
	const actorSteps = new Map();
	const actorSyncCalls = new Map();

	const createGodotWorkers = async () => {
		instantiateCount++;
		const heap = new Uint8Array(65536);
		let allocPtr = 64;
		const strings = new Map();
		let nextStrPtr = 32768;

		const mod = {
			HEAPU8: heap,
			HEAP32: new Int32Array(heap.buffer),
			onSyncHostCall: null,
			_malloc(n) {
				const p = allocPtr;
				allocPtr += Math.max(16, (n + 7) & ~7);
				return p;
			},
			_free(p) {
				if (p) freedPtrs.push(p);
			},
			UTF8ToString(ptr) {
				return strings.get(ptr) ?? "";
			},
			_godot_workers_free_str(ptr) {
				strings.delete(ptr);
			},
			_godot_workers_init() {
				initCount++;
				return 0;
			},
			_godot_workers_reseed_rng() {
				reseedCount++;
				return 0;
			},
			_godot_workers_mp_start_server() {
				return 0;
			},
			_godot_workers_step() {
				return 0;
			},
			_godot_workers_pop_event() {
				return 0;
			},
			_godot_workers_pop_host_call() {
				return 0;
			},
			ccall(name, _retType, _argTypes, args) {
				if (name === "godot_workers_mount_file") {
					mounted.push(args[0]);
					return 0;
				}
				if (name === "godot_workers_precompile_script") {
					precompiled.push(args[0]);
					return 0;
				}
				if (name === "godot_workers_load_gdscript") {
					httpLoaded = args[0];
					return 0;
				}
				if (name === "godot_workers_load_node_script") {
					return 0;
				}
				if (name === "godot_workers_actor_create") {
					const id = nextActorId++;
					actorSteps.set(id, 0);
					return id;
				}
				if (name === "godot_workers_actor_call_node") {
					const [actorId, _nodePath, method, argJson] = args;
					const syncRes = mod.onSyncHostCall
						? JSON.parse(mod.onSyncHostCall(JSON.stringify({ op: "env.var", args: { name: "ACTOR_TAG" } })))
						: null;
					actorSyncCalls.set(actorId, syncRes?.value ?? null);
					const ptr = nextStrPtr++;
					strings.set(ptr, JSON.stringify({ actorId, method, argJson, envTag: syncRes?.value ?? null }));
					return ptr;
				}
				if (name === "godot_workers_call_node") {
					const ptr = nextStrPtr++;
					strings.set(ptr, JSON.stringify({ legacy: true, method: args[1] }));
					return ptr;
				}
				return 0;
			},
		};

		if (multiActor) {
			mod._godot_workers_precompile_script = () => 0;
			mod._godot_workers_actor_create = () => 0;
			mod._godot_workers_actor_destroy = (actorId) => {
				destroyedActors.push(actorId);
				return 0;
			};
			mod._godot_workers_actor_step = (actorId) => {
				actorSteps.set(actorId, (actorSteps.get(actorId) || 0) + 1);
				return 0;
			};
			mod._godot_workers_actor_pop_event = () => 0;
			mod._godot_workers_actor_pop_host_call = () => 0;
			mod._godot_workers_actor_peer_connect = () => 0;
			mod._godot_workers_actor_peer_disconnect = () => 0;
			mod._godot_workers_actor_peer_packet = () => 0;
		}

		return mod;
	};

	return {
		createGodotWorkers,
		stats: () => ({
			instantiateCount,
			initCount,
			reseedCount,
			destroyedActors,
			freedPtrs,
			mounted,
			precompiled,
			httpLoaded,
			actorSteps,
			actorSyncCalls,
		}),
	};
}

function makeMockCtx() {
	return {
		blockConcurrencyWhile: (fn) => fn(),
		waitUntil: () => {},
		storage: { sql: { exec: () => ({ toArray: () => [] }) } },
	};
}

test("shared pre-warmed runtime hosts multiple isolated actors on one WASM instance", async () => {
	const mock = createMockEmscriptenFactory({ multiActor: true });
	const sharedRuntime = createSharedGodotRuntime({
		wasmModule: {},
		createGodotWorkers: mock.createGodotWorkers,
		scripts: { "res://actor.gd": "extends Node\n" },
		precompileScripts: ["res://actor.gd"],
		httpScript: "extends Object\n",
	});

	await sharedRuntime.prewarm();
	assert.equal(mock.stats().instantiateCount, 1);
	assert.equal(mock.stats().initCount, 1);
	assert.deepEqual(mock.stats().mounted, ["res://actor.gd"]);
	assert.deepEqual(mock.stats().precompiled, ["res://actor.gd"]);
	assert.equal(mock.stats().httpLoaded, "extends Object\n");

	const initializedNames = [];
	const ActorClass = createGodotDurableObjectClass({
		wasmModule: {},
		createGodotWorkers: mock.createGodotWorkers,
		sharedRuntime,
		scripts: { "res://actor.gd": "extends Node\n" },
		mainScript: "res://actor.gd",
		onInit(actor) {
			initializedNames.push(actor.actorName);
		},
	});

	const a1 = new ActorClass(makeMockCtx(), { ACTOR_TAG: "alpha" });
	const a2 = new ActorClass(makeMockCtx(), { ACTOR_TAG: "beta" });

	await a1.ensureReady("actor-one");
	await a2.ensureReady("actor-two");

	assert.equal(mock.stats().instantiateCount, 1, "must not re-instantiate WASM for additional actors");
	assert.equal(mock.stats().initCount, 1, "must not re-run _godot_workers_init for additional actors");
	assert.equal(a1.useMultiActor, true);
	assert.equal(a2.useMultiActor, true);
	assert.equal(a1.actorId, 1);
	assert.equal(a2.actorId, 2);
	assert.equal(a1.actorName, "actor-one");
	assert.equal(a1.roomName, "actor-one", "roomName alias stays in sync with actorName");
	assert.deepEqual(initializedNames, ["actor-one", "actor-two"]);

	const r1 = JSON.parse(a1.callNode("Main", "ping", "1"));
	const r2 = JSON.parse(a2.callNode("Main", "ping", "2"));
	assert.equal(r1.envTag, "alpha");
	assert.equal(r2.envTag, "beta");
	assert.equal(r1.actorId, 1);
	assert.equal(r2.actorId, 2);
	assert.equal(mock.stats().reseedCount, 1, "RNG re-seeded exactly once per isolate on first wake");

	const evBufBefore = a2.evBuf;
	a2.destroy();
	assert.deepEqual(mock.stats().destroyedActors, [2], "destroy() calls _godot_workers_actor_destroy");
	assert.ok(mock.stats().freedPtrs.includes(evBufBefore), "destroy() frees evBuf");
	assert.equal(a2.actorId, 0);
	assert.equal(a2.mod, null);
});

test("falls back cleanly to dedicated per-actor WASM when multi-actor exports are absent", async () => {
	const mock = createMockEmscriptenFactory({ multiActor: false });
	const sharedRuntime = createSharedGodotRuntime({
		wasmModule: {},
		createGodotWorkers: mock.createGodotWorkers,
		scripts: { "res://actor.gd": "extends Node\n" },
	});

	const ActorClass = createGodotDurableObjectClass({
		wasmModule: {},
		createGodotWorkers: mock.createGodotWorkers,
		sharedRuntime,
		scripts: { "res://actor.gd": "extends Node\n" },
		mainScript: "res://actor.gd",
	});

	const a1 = new ActorClass(makeMockCtx(), {});
	await a1.ensureReady("legacy-actor");
	assert.equal(a1.useMultiActor, false);
	const res = JSON.parse(a1.callNode("Main", "ping", ""));
	assert.equal(res.legacy, true);
});
