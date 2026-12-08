/**
 * Bridges synchronous and asynchronous Cloudflare Workers bindings
 * (DO SQLite, DO Storage, KV, D1, DO stubs, outbound fetch, env vars)
 * to GDScript's CFStorage / CFEnv / CFPromise classes.
 */

export function handleSyncHostCall(ctx, env, reqJson, customSyncHandlers = null, actor = null) {
	let req;
	try {
		req = JSON.parse(reqJson);
	} catch (err) {
		return JSON.stringify({ ok: false, error: `Invalid sync host JSON: ${err.message}` });
	}

	const op = req?.op;
	const args = req?.args || {};

	try {
		if (customSyncHandlers && typeof customSyncHandlers[op] === "function") {
			const val = customSyncHandlers[op](args, { ctx, env, actor });
			return JSON.stringify({ ok: true, value: val === undefined ? null : val });
		}

		if (op === "env.var") {
			const name = String(args.name || "");
			const val = env && name in env ? env[name] : null;
			return JSON.stringify({ ok: true, value: val === undefined ? null : val });
		}

		if (op === "storage.sql") {
			if (!ctx?.storage?.sql) {
				return JSON.stringify({ ok: false, error: "Durable Object SQLite storage is not available in this context" });
			}
			const query = String(args.query || "");
			const params = Array.isArray(args.params) ? args.params : [];
			const cursor = ctx.storage.sql.exec(query, ...params);
			const rows = typeof cursor?.toArray === "function" ? cursor.toArray() : [];
			return JSON.stringify({ ok: true, value: rows });
		}

		return JSON.stringify({ ok: false, error: `Unsupported sync op: ${op}` });
	} catch (err) {
		return JSON.stringify({ ok: false, error: String(err?.message || err) });
	}
}

export async function executeAsyncHostCall(ctx, env, op, args = {}, customHandlers = null, actor = null) {
	if (customHandlers && typeof customHandlers[op] === "function") {
		const val = await customHandlers[op](args, { ctx, env, actor });
		return val === undefined ? null : val;
	}

	switch (op) {
		case "storage.get": {
			if (!ctx?.storage) throw new Error("Durable Object storage not available");
			const val = await ctx.storage.get(String(args.key || ""));
			return val === undefined ? null : val;
		}
		case "storage.put": {
			if (!ctx?.storage) throw new Error("Durable Object storage not available");
			await ctx.storage.put(String(args.key || ""), args.value);
			return true;
		}
		case "storage.delete": {
			if (!ctx?.storage) throw new Error("Durable Object storage not available");
			return await ctx.storage.delete(String(args.key || ""));
		}
		case "storage.setAlarm": {
			if (!ctx?.storage) throw new Error("Durable Object storage not available");
			const delayMs = Math.max(0, Number(args.delay_ms || 0));
			await ctx.storage.setAlarm(Date.now() + delayMs);
			return true;
		}
		case "kv.get": {
			const ns = env?.[args.binding];
			if (!ns) throw new Error(`Missing KV binding: ${args.binding}`);
			const val = await ns.get(String(args.key || ""));
			return val === undefined ? null : val;
		}
		case "kv.put": {
			const ns = env?.[args.binding];
			if (!ns) throw new Error(`Missing KV binding: ${args.binding}`);
			await ns.put(String(args.key || ""), String(args.value ?? ""));
			return true;
		}
		case "kv.delete": {
			const ns = env?.[args.binding];
			if (!ns) throw new Error(`Missing KV binding: ${args.binding}`);
			await ns.delete(String(args.key || ""));
			return true;
		}
		case "d1.all":
		case "d1.first":
		case "d1.run": {
			const db = env?.[args.binding];
			if (!db) throw new Error(`Missing D1 binding: ${args.binding}`);
			let stmt = db.prepare(String(args.sql || ""));
			if (Array.isArray(args.params) && args.params.length > 0) {
				stmt = stmt.bind(...args.params);
			}
			if (op === "d1.all") {
				const res = await stmt.all();
				return res?.results ?? [];
			}
			if (op === "d1.first") {
				const row = await stmt.first();
				return row === undefined ? null : row;
			}
			const runRes = await stmt.run();
			return { success: Boolean(runRes?.success), meta: runRes?.meta ?? {} };
		}
		case "do.fetch": {
			const ns = env?.[args.binding];
			if (!ns) throw new Error(`Missing Durable Object binding: ${args.binding}`);
			const name = String(args.name || "default");
			const stub = ns.get(ns.idFromName(name));
			const reqPath = String(args.path || "/");
			const url = reqPath.startsWith("http") ? reqPath : `https://do.internal${reqPath.startsWith("/") ? "" : "/"}${reqPath}`;
			const method = String(args.method || "GET").toUpperCase();
			const init = { method };
			if (method !== "GET" && method !== "HEAD" && args.body) {
				init.body = String(args.body);
			}
			const resp = await stub.fetch(url, init);
			const text = await resp.text();
			return { status: resp.status, body: text };
		}
		case "r2.get": {
			const bucket = env?.[args.binding];
			if (!bucket) throw new Error(`Missing R2 binding: ${args.binding}`);
			const obj = await bucket.get(String(args.key || ""));
			if (!obj) return null;
			return await obj.text();
		}
		case "r2.put": {
			const bucket = env?.[args.binding];
			if (!bucket) throw new Error(`Missing R2 binding: ${args.binding}`);
			const opts = args.httpMetadata ? { httpMetadata: args.httpMetadata } : undefined;
			await bucket.put(String(args.key || ""), String(args.value ?? ""), opts);
			return true;
		}
		case "r2.delete": {
			const bucket = env?.[args.binding];
			if (!bucket) throw new Error(`Missing R2 binding: ${args.binding}`);
			await bucket.delete(String(args.key || ""));
			return true;
		}
		case "fetch": {
			const url = String(args.url || "");
			const method = String(args.method || "GET").toUpperCase();
			const init = { method, headers: args.headers || {} };
			if (method !== "GET" && method !== "HEAD" && args.body) {
				init.body = String(args.body);
			}
			const resp = await fetch(url, init);
			const text = await resp.text();
			return { status: resp.status, body: text };
		}
		default:
			throw new Error(`Unsupported async op: ${op}`);
	}
}
