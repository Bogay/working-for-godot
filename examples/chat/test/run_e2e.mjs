import { spawn } from "node:child_process";
import assert from "node:assert/strict";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const demoDir = path.resolve(__dirname, "..");
const repoDir = path.resolve(demoDir, "..");
const clientDir = path.join(demoDir, "client");
const godotBin = path.join(repoDir, "bin", "godot");
const tmpDir = path.join(repoDir, ".tmp");

const PORT = 8788;
const BASE_URL = `http://127.0.0.1:${PORT}`;
const ROOM = `e2e-chat-${Date.now()}`;
const ROOM_WS_URL = `ws://127.0.0.1:${PORT}/room/${ROOM}`;

function spawnLogged(cmd, args, opts = {}) {
	const child = spawn(cmd, args, { stdio: ["ignore", "pipe", "pipe"], ...opts });
	let stdout = "";
	let stderr = "";
	const listeners = [];

	function handleChunk(chunk, isErr) {
		const text = chunk.toString("utf8");
		if (isErr) stderr += text;
		else stdout += text;
		for (const cb of listeners) cb(text, `${stdout}\n${stderr}`);
	}

	child.stdout.on("data", (d) => handleChunk(d, false));
	child.stderr.on("data", (d) => handleChunk(d, true));

	const done = new Promise((resolve, reject) => {
		child.on("error", reject);
		child.on("exit", (code, signal) => resolve({ code, signal, stdout, stderr }));
	});

	function waitForOutput(substring, timeoutMs = 15000) {
		const combined = `${stdout}\n${stderr}`;
		if (combined.includes(substring)) return Promise.resolve();
		return new Promise((resolve, reject) => {
			const timer = setTimeout(() => {
				reject(new Error(`Timed out waiting for '${substring}' in ${cmd}:\n${stdout}\n${stderr}`));
			}, timeoutMs);
			listeners.push((_chunk, full) => {
				if (full.includes(substring)) {
					clearTimeout(timer);
					resolve();
				}
			});
		});
	}

	return { child, done, waitForOutput, getOutput: () => ({ stdout, stderr }) };
}

async function stopProcess(proc) {
	if (proc.child.exitCode !== null || proc.child.signalCode !== null) return;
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

async function waitForHealth(wranglerProc, timeoutMs = 30000) {
	const deadline = Date.now() + timeoutMs;
	let lastErr = null;
	while (Date.now() < deadline) {
		const exited = await Promise.race([
			wranglerProc.done.then((r) => r),
			new Promise((r) => setTimeout(() => r(null), 10)),
		]);
		if (exited) {
			throw new Error(`wrangler dev exited prematurely (${exited.code}):\n${exited.stdout}\n${exited.stderr}`);
		}
		try {
			const res = await fetch(`${BASE_URL}/api/health`);
			if (res.ok) {
				const json = await res.json();
				assert.equal(json.ok, true);
				assert.equal(json.app, "godot-workers-chat");
				return json;
			}
			lastErr = new Error(`HTTP ${res.status}`);
		} catch (err) {
			lastErr = err;
		}
		await new Promise((r) => setTimeout(r, 250));
	}
	throw new Error(`Timed out waiting for wrangler dev: ${lastErr}`);
}

function assertCleanOutput(name, res) {
	const rawCombined = `${res.stdout}\n${res.stderr}`;
	// Godot's ResourceLoader probes for optional .gd.import sidecars in FileAccessMemory on preload()
	const filtered = rawCombined
		.split("\n")
		.filter((line) => !line.includes("Can't find file 'res://") || !line.includes(".gd.import'"))
		.join("\n");
	assert.ok(!filtered.includes("SCRIPT ERROR:"), `${name} reported SCRIPT ERROR:\n${filtered}`);
	assert.ok(!filtered.includes("ERROR:"), `${name} reported ERROR:\n${filtered}`);
	assert.ok(!filtered.includes("MD5"), `${name} reported MD5 issue:\n${filtered}`);
	assert.ok(!filtered.includes("checksum"), `${name} reported checksum issue:\n${filtered}`);
	assert.ok(!filtered.includes("Caller does not have permission"), `${name} permission error:\n${filtered}`);
	assert.ok(!filtered.includes("Method not found"), `${name} missing RPC method:\n${filtered}`);
	assert.ok(!filtered.includes("Uncaught"), `${name} uncaught exception:\n${filtered}`);
}

function parsePassSummary(stdout) {
	const line = stdout.split("\n").find((l) => l.includes("CHAT_CLIENT_PASS "));
	assert.ok(line, `Missing CHAT_CLIENT_PASS in output:\n${stdout}`);
	const idx = line.indexOf("CHAT_CLIENT_PASS ");
	return JSON.parse(line.slice(idx + "CHAT_CLIENT_PASS ".length));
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

	try {
		const health = await waitForHealth(wranglerProc);
		console.log("[e2e-chat] Health OK:", JSON.stringify(health));

		// 1. Edge auth check: invalid JWT must be rejected with 401 BEFORE waking the Durable Object
		const badAuthRes = await fetch(`${BASE_URL}/room/${ROOM}?token=not.a.valid.jwt`);
		assert.equal(badAuthRes.status, 401, `Expected 401 for invalid JWT, got ${badAuthRes.status}`);
		console.log("[e2e-chat] Invalid JWT rejected at edge with HTTP 401");

		// 2. Mint a real signed HS256 JWT for Alice via POST /api/login
		const loginRes = await fetch(`${BASE_URL}/api/login`, {
			method: "POST",
			headers: { "content-type": "application/json" },
			body: JSON.stringify({ name: "Alice" }),
		});
		assert.equal(loginRes.status, 200);
		const loginJson = await loginRes.json();
		assert.equal(loginJson.ok, true);
		assert.equal(loginJson.name, "Alice");
		assert.ok(typeof loginJson.token === "string" && loginJson.token.split(".").length === 3);
		console.log("[e2e-chat] Minted JWT for Alice via /api/login");

		const clientEnv = {
			...process.env,
			XDG_DATA_HOME: tmpDir,
			XDG_CONFIG_HOME: tmpDir,
			XDG_CACHE_HOME: tmpDir,
		};

		// 3. Launch Alice (JWT-verified) and Bob (guest) concurrently as real Godot 4.7 clients
		const alice = spawnLogged(
			godotBin,
			[
				"--headless",
				"--path",
				clientDir,
				"--",
				`--url=${ROOM_WS_URL}`,
				"--name=SpoofedName", // Server must override with verified JWT sub ("Alice")
				`--token=${loginJson.token}`,
				"--autotest-typing",
				"--autotest-send=Hello from verified Alice!",
				"--autotest-expect=Hello from guest Bob!",
			],
			{ env: clientEnv }
		);
		await alice.waitForOutput("CHAT_CONNECTED", 15000);

		const bob = spawnLogged(
			godotBin,
			[
				"--headless",
				"--path",
				clientDir,
				"--",
				`--url=${ROOM_WS_URL}`,
				"--name=Bob",
				"--autotest-send=Hello from guest Bob!",
				"--autotest-expect=Hello from verified Alice!",
			],
			{ env: clientEnv }
		);

		const [aliceRes, bobRes] = await Promise.all([alice.done, bob.done]);
		console.log("[e2e-chat] Alice output:\n" + aliceRes.stdout + aliceRes.stderr);
		console.log("[e2e-chat] Bob output:\n" + bobRes.stdout + bobRes.stderr);

		assert.equal(aliceRes.code, 0, `Alice exited with ${aliceRes.code}`);
		assert.equal(bobRes.code, 0, `Bob exited with ${bobRes.code}`);

		const aliceSummary = parsePassSummary(aliceRes.stdout);
		const bobSummary = parsePassSummary(bobRes.stdout);
		assert.equal(aliceSummary.name, "Alice", "Verified JWT sub must override client-supplied name");
		assert.equal(aliceSummary.verified, true, "Alice should be marked verified");
		assert.equal(bobSummary.name, "Bob");
		assert.equal(bobSummary.verified, false, "Bob should be guest (unverified)");
		assert.ok(bobSummary.history_on_join >= 2, `Bob should receive prior history on join, got ${bobSummary.history_on_join}`);

		// 4. Launch a 3rd late-joining client (Charlie) to verify room history replay
		const charlie = spawnLogged(
			godotBin,
			[
				"--headless",
				"--path",
				clientDir,
				"--",
				`--url=${ROOM_WS_URL}`,
				"--name=Charlie",
				"--autotest-expect=Hello from verified Alice!",
			],
			{ env: clientEnv }
		);
		const charlieRes = await charlie.done;
		assert.equal(charlieRes.code, 0, `Charlie exited with ${charlieRes.code}`);
		const charlieSummary = parsePassSummary(charlieRes.stdout);
		assert.ok(charlieSummary.history_on_join >= 4, `Charlie should receive full history, got ${charlieSummary.history_on_join}`);
		console.log("[e2e-chat] Charlie late-join history replay verified:", JSON.stringify(charlieSummary));

		// 5. Verify REST snapshot endpoint (/api/room/<room>)
		const snapRes = await fetch(`${BASE_URL}/api/room/${ROOM}`);
		assert.equal(snapRes.status, 200);
		const snap = await snapRes.json();
		assert.equal(snap.room, ROOM);
		assert.ok(snap.state.messages.some((m) => m.sender === "Alice" && m.verified === true && m.text.includes("Hello from verified Alice!")));
		assert.ok(snap.state.messages.some((m) => m.sender === "Bob" && m.verified === false && m.text.includes("Hello from guest Bob!")));
		console.log(`[e2e-chat] REST room snapshot verified (${snap.state.message_count} messages)`);

		assertCleanOutput("alice", aliceRes);
		assertCleanOutput("bob", bobRes);
		assertCleanOutput("charlie", charlieRes);
		assertCleanOutput("wrangler", wranglerProc.getOutput());

		console.log("[e2e-chat] ALL WORKERS CHAT E2E TESTS PASSED");
	} catch (err) {
		const wOut = wranglerProc.getOutput();
		console.error("[e2e-chat] wrangler dev output on failure:\n" + wOut.stdout + wOut.stderr);
		throw err;
	} finally {
		await stopProcess(wranglerProc);
	}
}

main().catch((err) => {
	console.error(err);
	process.exit(1);
});
