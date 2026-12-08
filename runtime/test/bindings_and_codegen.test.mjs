import test from "node:test";
import assert from "node:assert/strict";
import { handleSyncHostCall, executeAsyncHostCall } from "../src/host_bridge.js";

test("handleSyncHostCall supports env.var and storage.sql", () => {
	const mockCtx = {
		storage: {
			sql: {
				exec(query, ...params) {
					return {
						toArray() {
							return [{ query, params, ok: 1 }];
						},
					};
				},
			},
		},
	};
	const mockEnv = { API_MODE: "edge-prod" };

	const envRes = JSON.parse(handleSyncHostCall(mockCtx, mockEnv, JSON.stringify({ op: "env.var", args: { name: "API_MODE" } })));
	assert.equal(envRes.ok, true);
	assert.equal(envRes.value, "edge-prod");

	const missingRes = JSON.parse(handleSyncHostCall(mockCtx, mockEnv, JSON.stringify({ op: "env.var", args: { name: "NOPE" } })));
	assert.equal(missingRes.ok, true);
	assert.equal(missingRes.value, null);

	const sqlRes = JSON.parse(
		handleSyncHostCall(mockCtx, mockEnv, JSON.stringify({ op: "storage.sql", args: { query: "SELECT ? as x", params: [42] } }))
	);
	assert.equal(sqlRes.ok, true);
	assert.deepEqual(sqlRes.value, [{ query: "SELECT ? as x", params: [42], ok: 1 }]);
});

test("executeAsyncHostCall supports storage, KV, D1, and DO fetch", async () => {
	const store = new Map();
	const kvStore = new Map();
	let alarmAt = 0;

	const mockCtx = {
		storage: {
			async get(k) { return store.get(k); },
			async put(k, v) { store.set(k, v); },
			async delete(k) { return store.delete(k); },
			async setAlarm(ts) { alarmAt = ts; },
		},
	};

	const mockEnv = {
		MY_KV: {
			async get(k) { return kvStore.get(k) ?? null; },
			async put(k, v) { kvStore.set(k, v); },
			async delete(k) { kvStore.delete(k); },
		},
		MY_DB: {
			prepare(sql) {
				let bound = [];
				return {
					bind(...args) { bound = args; return this; },
					async all() { return { results: [{ sql, bound }] }; },
					async first() { return { sql, bound }; },
					async run() { return { success: true, meta: { changes: 1 } }; },
				};
			},
		},
		OTHER_DO: {
			idFromName(name) { return `id:${name}`; },
			get(id) {
				return {
					async fetch(url, init) {
						return new Response(JSON.stringify({ id, url, method: init.method }), { status: 200 });
					},
				};
			},
		},
	};

	assert.equal(await executeAsyncHostCall(mockCtx, mockEnv, "storage.put", { key: "k1", value: { a: 1 } }), true);
	assert.deepEqual(await executeAsyncHostCall(mockCtx, mockEnv, "storage.get", { key: "k1" }), { a: 1 });
	assert.equal(await executeAsyncHostCall(mockCtx, mockEnv, "storage.setAlarm", { delay_ms: 5000 }), true);
	assert.ok(alarmAt > Date.now());

	assert.equal(await executeAsyncHostCall(mockCtx, mockEnv, "kv.put", { binding: "MY_KV", key: "hello", value: "world" }), true);
	assert.equal(await executeAsyncHostCall(mockCtx, mockEnv, "kv.get", { binding: "MY_KV", key: "hello" }), "world");
	assert.equal(await executeAsyncHostCall(mockCtx, mockEnv, "kv.delete", { binding: "MY_KV", key: "hello" }), true);
	assert.equal(await executeAsyncHostCall(mockCtx, mockEnv, "kv.get", { binding: "MY_KV", key: "hello" }), null);

	const rows = await executeAsyncHostCall(mockCtx, mockEnv, "d1.all", { binding: "MY_DB", sql: "SELECT ?", params: ["ok"] });
	assert.deepEqual(rows, [{ sql: "SELECT ?", bound: ["ok"] }]);

	const doRes = await executeAsyncHostCall(mockCtx, mockEnv, "do.fetch", {
		binding: "OTHER_DO",
		name: "room-a",
		path: "/ping",
		method: "POST",
		body: "hi",
	});
	assert.equal(doRes.status, 200);
	assert.equal(JSON.parse(doRes.body).id, "id:room-a");
});

test("host bridge supports R2 bindings and custom async/sync hostCalls", async () => {
	const r2Store = new Map();
	const mockEnv = {
		MEDIA: {
			async put(k, v) {
				r2Store.set(k, v);
			},
			async get(k) {
				if (!r2Store.has(k)) return null;
				return { text: async () => r2Store.get(k) };
			},
			async delete(k) {
				r2Store.delete(k);
			},
		},
		SIGNING_KEY: "secret-key",
	};

	assert.equal(await executeAsyncHostCall(null, mockEnv, "r2.put", { binding: "MEDIA", key: "a.txt", value: "hello" }), true);
	assert.equal(await executeAsyncHostCall(null, mockEnv, "r2.get", { binding: "MEDIA", key: "a.txt" }), "hello");
	assert.equal(await executeAsyncHostCall(null, mockEnv, "r2.delete", { binding: "MEDIA", key: "a.txt" }), true);
	assert.equal(await executeAsyncHostCall(null, mockEnv, "r2.get", { binding: "MEDIA", key: "a.txt" }), null);

	const customAsync = {
		"crypto.sign": async ({ payload }, { env }) => `${env.SIGNING_KEY}:${payload}`,
	};
	const sig = await executeAsyncHostCall(null, mockEnv, "crypto.sign", { payload: "abc" }, customAsync);
	assert.equal(sig, "secret-key:abc");

	const customSync = {
		"math.double": ({ n }) => Number(n) * 2,
	};
	const syncRes = JSON.parse(
		handleSyncHostCall(null, mockEnv, JSON.stringify({ op: "math.double", args: { n: 21 } }), customSync)
	);
	assert.equal(syncRes.ok, true);
	assert.equal(syncRes.value, 42);
});
