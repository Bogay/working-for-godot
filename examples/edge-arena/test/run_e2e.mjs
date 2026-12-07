import { spawn } from "node:child_process";
import assert from "node:assert/strict";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const demoDir = path.resolve(__dirname, "..");
const repoDir = path.resolve(demoDir, "..");
const clientDemoDir = path.join(demoDir, "client");
const godotBin = path.join(repoDir, "bin", "godot");
const tmpDir = path.join(repoDir, ".tmp");

const PORT = 8787;
const BASE_URL = `http://127.0.0.1:${PORT}`;
const ROOM = "e2e-arena";
const ROOM_WS_URL = `ws://127.0.0.1:${PORT}/room/${ROOM}`;
const SPECTATE_WS_URL = `ws://127.0.0.1:${PORT}/spectate/${ROOM}`;

function spawnLogged(cmd, args, opts = {}) {
	const child = spawn(cmd, args, {
		stdio: ["ignore", "pipe", "pipe"],
		...opts,
	});
	let stdout = "";
	let stderr = "";
	const lineListeners = [];

	function handleChunk(chunk, isErr) {
		const text = chunk.toString("utf8");
		if (isErr) {
			stderr += text;
		} else {
			stdout += text;
		}
		for (const cb of lineListeners) {
			cb(text, `${stdout}\n${stderr}`);
		}
	}

	child.stdout.on("data", (d) => handleChunk(d, false));
	child.stderr.on("data", (d) => handleChunk(d, true));

	const done = new Promise((resolve, reject) => {
		child.on("error", reject);
		child.on("exit", (code, signal) => {
			resolve({ code, signal, stdout, stderr });
		});
	});

	function waitForOutput(substring, timeoutMs = 15000) {
		const combined = `${stdout}\n${stderr}`;
		if (combined.includes(substring)) {
			return Promise.resolve();
		}
		return new Promise((resolve, reject) => {
			const timer = setTimeout(() => {
				reject(new Error(`Timed out waiting for '${substring}' in ${cmd}:\n${stdout}\n${stderr}`));
			}, timeoutMs);
			lineListeners.push((_chunk, full) => {
				if (full.includes(substring)) {
					clearTimeout(timer);
					resolve();
				}
			});
		});
	}

	return {
		child,
		done,
		waitForOutput,
		getOutput: () => ({ stdout, stderr }),
	};
}

async function waitForServerReady(wranglerProc, timeoutMs = 30000) {
	const deadline = Date.now() + timeoutMs;
	let lastErr = null;
	while (Date.now() < deadline) {
		const exitCheck = await Promise.race([
			wranglerProc.done.then((res) => res),
			new Promise((r) => setTimeout(() => r(null), 10)),
		]);
		if (exitCheck) {
			throw new Error(
				`wrangler dev exited prematurely (${exitCheck.code}):\n${exitCheck.stdout}\n${exitCheck.stderr}`
			);
		}
		try {
			const [htmlRes, healthRes] = await Promise.all([
				fetch(`${BASE_URL}/`),
				fetch(`${BASE_URL}/api/health`),
			]);
			if (htmlRes.ok && healthRes.ok) {
				const html = await htmlRes.text();
				const health = await healthRes.json();
				assert.ok(html.includes("Edge Arena"), "GET / HTML should mention Edge Arena");
				assert.ok(html.includes("/play/"), "GET / HTML should link to /play/");
				assert.equal(health.ok, true, `Expected health.ok === true, got ${JSON.stringify(health)}`);
				return { htmlLength: html.length, health };
			}
			lastErr = new Error(`HTTP ${htmlRes.status}/${healthRes.status}`);
		} catch (err) {
			lastErr = err;
		}
		await new Promise((r) => setTimeout(r, 250));
	}
	throw new Error(`Timed out waiting for wrangler dev: ${lastErr}`);
}

async function stopProcess(proc) {
	if (proc.child.exitCode !== null || proc.child.signalCode !== null) {
		return;
	}
	proc.child.kill("SIGTERM");
	const exited = await Promise.race([
		proc.done.then(() => true),
		new Promise((r) => setTimeout(() => r(false), 3000)),
	]);
	if (!exited) {
		proc.child.kill("SIGKILL");
		await proc.done.catch(() => {});
	}
}

function assertCleanOutput(name, res) {
	const combined = `${res.stdout}\n${res.stderr}`;
	assert.ok(!combined.includes("ERROR:"), `${name} reported ERROR:\n${combined}`);
	assert.ok(!combined.includes("MD5"), `${name} reported MD5 issue:\n${combined}`);
	assert.ok(!combined.includes("checksum"), `${name} reported checksum issue:\n${combined}`);
	assert.ok(
		!combined.includes("Caller does not have permission"),
		`${name} reported permission error:\n${combined}`
	);
	assert.ok(!combined.includes("Method not found"), `${name} reported missing RPC method:\n${combined}`);
	assert.ok(!combined.includes("Uncaught"), `${name} reported uncaught exception:\n${combined}`);
}

function openSpectator(url) {
	const snapshots = [];
	const waiters = [];
	const maxScoresByName = new Map();
	let ws = null;

	const opened = new Promise((resolve, reject) => {
		ws = new WebSocket(url);
		ws.addEventListener("open", () => resolve(ws));
		ws.addEventListener("error", (ev) => reject(new Error(`Spectator WS error: ${ev.message || "unknown"}`)));
		ws.addEventListener("message", (ev) => {
			const msg = JSON.parse(String(ev.data));
			if (msg.type === "snapshot" && msg.state) {
				snapshots.push(msg);
				for (const p of msg.state.players || []) {
					const prev = maxScoresByName.get(p.name) ?? -1;
					if (p.score > prev) {
						maxScoresByName.set(p.name, p.score);
					}
				}
				for (let i = waiters.length - 1; i >= 0; i--) {
					if (waiters[i].pred(msg, snapshots)) {
						const { resolve: resFn, timer } = waiters.splice(i, 1)[0];
						clearTimeout(timer);
						resFn(msg);
					}
				}
			}
		});
	});

	function waitFor(label, pred, timeoutMs = 15000) {
		for (const s of snapshots) {
			if (pred(s, snapshots)) {
				return Promise.resolve(s);
			}
		}
		return new Promise((resolve, reject) => {
			const timer = setTimeout(() => {
				reject(new Error(`Timed out waiting for spectator condition '${label}'`));
			}, timeoutMs);
			waiters.push({ pred, resolve, timer });
		});
	}

	function waitForNext(label, pred, timeoutMs = 15000) {
		const startIdx = snapshots.length;
		return new Promise((resolve, reject) => {
			const timer = setTimeout(() => {
				reject(new Error(`Timed out waiting for next spectator condition '${label}'`));
			}, timeoutMs);
			waiters.push({
				pred: (msg, all) => all.length > startIdx && pred(msg, all),
				resolve,
				timer,
			});
		});
	}

	return {
		opened,
		sendAction: (type) => ws.send(JSON.stringify({ type })),
		waitFor,
		waitForNext,
		getSnapshots: () => snapshots,
		getMaxScores: () => maxScoresByName,
		close: () => {
			if (ws && ws.readyState < WebSocket.CLOSING) {
				ws.close();
			}
		},
	};
}

async function verifyChunkedWebAssets() {
	const redirectRes = await fetch(`${BASE_URL}/play?room=${ROOM}`, { redirect: "manual" });
	assert.equal(redirectRes.status, 302, `Expected GET /play redirect 302, got ${redirectRes.status}`);
	const locationHdr = redirectRes.headers.get("location") || "";
	assert.ok(
		locationHdr.endsWith(`/play/?room=${ROOM}`),
		`Expected redirect to /play/?room=${ROOM}, got ${locationHdr}`
	);

	const playRes = await fetch(`${BASE_URL}/play/`);
	assert.equal(playRes.status, 200, `Expected GET /play/ 200, got ${playRes.status}`);
	const playHtml = await playRes.text();
	assert.ok(playHtml.includes("WASM_PARTS"), "Loader HTML missing WASM_PARTS");
	assert.ok(playHtml.includes("WASM_TOTAL_SIZE"), "Loader HTML missing WASM_TOTAL_SIZE");
	assert.ok(playHtml.includes("fetchChunkedWasm"), "Loader HTML missing fetchChunkedWasm");

	const [jsRes, pckRes, rawWasmRes] = await Promise.all([
		fetch(`${BASE_URL}/play/index.js`),
		fetch(`${BASE_URL}/play/index.pck`),
		fetch(`${BASE_URL}/play/index.wasm`),
	]);
	assert.equal(jsRes.status, 200, `Expected GET /play/index.js 200, got ${jsRes.status}`);
	assert.equal(pckRes.status, 200, `Expected GET /play/index.pck 200, got ${pckRes.status}`);
	assert.ok(
		rawWasmRes.status !== 200 || !(rawWasmRes.headers.get("content-type") || "").includes("application/wasm"),
		"Unsplit /play/index.wasm must not be served as application/wasm static asset"
	);

	const partsMatch = playHtml.match(/const WASM_PARTS = (\[.*?\]);/);
	const sizeMatch = playHtml.match(/const WASM_TOTAL_SIZE = (\d+);/);
	assert.ok(partsMatch, "Could not parse WASM_PARTS from /play/");
	assert.ok(sizeMatch, "Could not parse WASM_TOTAL_SIZE from /play/");
	const wasmParts = JSON.parse(partsMatch[1]);
	const wasmTotalSize = Number(sizeMatch[1]);
	assert.ok(wasmParts.length >= 2, `Expected >= 2 WASM chunks, got ${wasmParts.length}`);

	const partResponses = await Promise.all(
		wasmParts.map(async (part) => {
			const resp = await fetch(`${BASE_URL}/play/${part}`);
			assert.equal(resp.status, 200, `Chunk ${part} returned ${resp.status}`);
			return resp;
		})
	);

	const stream = new ReadableStream({
		async start(controller) {
			for (const resp of partResponses) {
				const reader = resp.body.getReader();
				let chunkLen = 0;
				while (true) {
					const { value, done } = await reader.read();
					if (done) break;
					chunkLen += value.byteLength;
					controller.enqueue(value);
				}
				assert.ok(chunkLen <= 16 * 1024 * 1024, `Chunk exceeded 16 MiB: ${chunkLen}`);
			}
			controller.close();
		},
	});

	const assembledResp = new Response(stream, {
		status: 200,
		headers: {
			"Content-Type": "application/wasm",
			"Content-Length": String(wasmTotalSize),
		},
	});
	const assembledBytes = new Uint8Array(await assembledResp.arrayBuffer());
	assert.equal(assembledBytes.byteLength, wasmTotalSize, "Reassembled WASM size mismatch");

	// Verify WASM binary magic (\0asm v1) and valid WebAssembly compilation
	const magic = [0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00];
	for (let i = 0; i < magic.length; i++) {
		assert.equal(assembledBytes[i], magic[i], `Invalid WASM header byte at ${i}`);
	}
	const compiledMod = await WebAssembly.compile(assembledBytes);
	assert.ok(compiledMod instanceof WebAssembly.Module, "Expected valid compiled WebAssembly.Module");

	console.log(
		`[e2e] Static Web client verified: ${wasmParts.length} WASM parts -> ${wasmTotalSize.toLocaleString()} bytes compiled cleanly`
	);
}

async function main() {
	const wranglerProc = spawnLogged(
		"wrangler",
		["dev", "--port", String(PORT), "--ip", "127.0.0.1"],
		{
			cwd: demoDir,
			env: {
				...process.env,
				XDG_CONFIG_HOME: tmpDir,
				TMPDIR: tmpDir,
				npm_config_cache: path.join(tmpDir, "npm-cache"),
			},
		}
	);

	let spectator = null;
	try {
		const { htmlLength, health } = await waitForServerReady(wranglerProc);
		console.log(`[e2e] Web UI (${htmlLength} bytes) & health OK:`, JSON.stringify(health));

		await verifyChunkedWebAssets();

		// 1. Verify /spectate/<room> & bot simulation
		spectator = openSpectator(SPECTATE_WS_URL);
		await spectator.opened;

		const initSnap = await spectator.waitFor("initial snapshot", (m) => m.type === "snapshot");
		assert.equal(initSnap.room, ROOM);

		spectator.sendAction("add_bot");
		const botFirstSnap = await spectator.waitForNext(
			"bot spawned",
			(m) => m.bots >= 1 && (m.state.players || []).some((p) => p.is_bot)
		);
		const firstBot = botFirstSnap.state.players.find((p) => p.is_bot);
		const movedSnap = await spectator.waitForNext(
			"bot tick & movement",
			(m) => {
				const b = (m.state.players || []).find((p) => p.id === firstBot.id);
				return (
					b &&
					m.state.tick > botFirstSnap.state.tick &&
					(Math.abs(b.x - firstBot.x) > 0.5 || Math.abs(b.y - firstBot.y) > 0.5)
				);
			}
		);
		console.log(
			`[e2e] Bot verified moving in DO tick ${botFirstSnap.state.tick} -> ${movedSnap.state.tick}`
		);

		spectator.sendAction("clear_bots");
		await spectator.waitForNext("bots cleared", (m) => m.bots === 0 && (m.state.players || []).length === 0);
		spectator.sendAction("reset");
		await spectator.waitForNext("arena reset", (m) =>
			(m.state.events || []).some((ev) => ev.message.includes("Arena scores reset"))
		);

		// 2. Launch two real Godot 4.7 clients running client-demo
		const clientEnv = {
			...process.env,
			XDG_DATA_HOME: tmpDir,
			XDG_CONFIG_HOME: tmpDir,
			XDG_CACHE_HOME: tmpDir,
		};

		const client1 = spawnLogged(
			godotBin,
			[
				"--headless",
				"--path",
				clientDemoDir,
				"--",
				`--url=${ROOM_WS_URL}`,
				"--name=Alice",
				"--autotest-coins=1",
			],
			{ env: clientEnv }
		);
		await client1.waitForOutput("CONNECTED", 15000);

		const client2 = spawnLogged(
			godotBin,
			[
				"--headless",
				"--path",
				clientDemoDir,
				"--",
				`--url=${ROOM_WS_URL}`,
				"--name=Bob",
				"--autotest-coins=1",
			],
			{ env: clientEnv }
		);

		const [res1, res2] = await Promise.all([client1.done, client2.done]);
		console.log("[e2e] client1 (Alice) output:\n" + res1.stdout + res1.stderr);
		console.log("[e2e] client2 (Bob) output:\n" + res2.stdout + res2.stderr);

		assert.equal(res1.code, 0, `client1 exited with ${res1.code}`);
		assert.equal(res2.code, 0, `client2 exited with ${res2.code}`);
		assert.ok(res1.stdout.includes("ARENA_CLIENT_PASS"), "Missing ARENA_CLIENT_PASS for Alice");
		assert.ok(res2.stdout.includes("ARENA_CLIENT_PASS"), "Missing ARENA_CLIENT_PASS for Bob");

		await spectator.waitFor(
			"spectator saw both Alice and Bob score >= 1",
			() => (spectator.getMaxScores().get("Alice") ?? 0) >= 1 && (spectator.getMaxScores().get("Bob") ?? 0) >= 1,
			5000
		);
		console.log(
			"[e2e] Spectator peak scores observed:",
			Object.fromEntries(spectator.getMaxScores().entries())
		);

		// 3. Check REST snapshot endpoint
		const apiRes = await fetch(`${BASE_URL}/api/room/${ROOM}`);
		assert.equal(apiRes.status, 200);
		const apiJson = await apiRes.json();
		assert.equal(apiJson.room, ROOM);
		assert.ok(apiJson.state.tick > 0, "Expected server tick > 0");

		spectator.close();
		await new Promise((r) => setTimeout(r, 150));

		// 4. Verify ZERO ERROR: / MD5 / RPC errors across all three processes
		assertCleanOutput("client1", res1);
		assertCleanOutput("client2", res2);
		assertCleanOutput("wrangler", wranglerProc.getOutput());

		console.log("[e2e] wrangler dev output:\n" + wranglerProc.getOutput().stdout + wranglerProc.getOutput().stderr);
		console.log("[e2e] ALL EDGE ARENA E2E TESTS PASSED");
	} catch (err) {
		const wOut = wranglerProc.getOutput();
		console.error("[e2e] wrangler dev output on failure:\n" + wOut.stdout + wOut.stderr);
		throw err;
	} finally {
		if (spectator) {
			spectator.close();
		}
		await stopProcess(wranglerProc);
	}
}

main().catch((err) => {
	console.error(err);
	process.exit(1);
});
