#!/usr/bin/env node
import { createHash } from "node:crypto";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const demoDir = path.resolve(__dirname, "..");
const repoDir = path.resolve(demoDir, "..");
const clientDir = path.join(demoDir, "client");
const publicDir = path.join(demoDir, "public");
const tmpDir = path.join(repoDir, ".tmp");
const godotBin = path.join(repoDir, "bin", "godot");
const loaderTemplatePath = path.join(__dirname, "web_loader.html");

const CHUNK_SIZE = 16 * 1024 * 1024;
const CF_ASSET_LIMIT = 25 * 1024 * 1024;

function runChecked(cmd, args, opts = {}) {
	const res = spawnSync(cmd, args, { stdio: "inherit", ...opts });
	if (res.error) throw res.error;
	if (res.status !== 0) throw new Error(`Command failed (${res.status}): ${cmd} ${args.join(" ")}`);
}

function main() {
	fs.mkdirSync(tmpDir, { recursive: true });
	fs.rmSync(publicDir, { recursive: true, force: true });
	fs.mkdirSync(publicDir, { recursive: true });

	const exportHtml = path.join(publicDir, "index.html");
	console.log("[build-web-client] Exporting Godot Web client to", publicDir);
	runChecked(
		godotBin,
		["--headless", "--path", clientDir, "--export-release", "Web", exportHtml],
		{
			cwd: clientDir,
			env: {
				...process.env,
				XDG_DATA_HOME: tmpDir,
				XDG_CONFIG_HOME: tmpDir,
				XDG_CACHE_HOME: tmpDir,
			},
		}
	);

	const generatedHtml = fs.readFileSync(exportHtml, "utf8");
	const configMatch = generatedHtml.match(/const GODOT_CONFIG = (\{.*\});/);
	if (!configMatch) {
		throw new Error("Could not extract GODOT_CONFIG from Godot exported index.html");
	}
	const godotConfig = JSON.parse(configMatch[1]);

	const wasmPath = path.join(publicDir, "index.wasm");
	const wasmBuf = fs.readFileSync(wasmPath);
	const totalSize = wasmBuf.byteLength;
	const sha256 = createHash("sha256").update(wasmBuf).digest("hex");

	const partNames = [];
	for (let offset = 0, idx = 0; offset < totalSize; offset += CHUNK_SIZE, idx++) {
		const slice = wasmBuf.subarray(offset, Math.min(offset + CHUNK_SIZE, totalSize));
		const partName = `index.wasm.part${String(idx).padStart(2, "0")}`;
		fs.writeFileSync(path.join(publicDir, partName), slice);
		partNames.push(partName);
	}
	fs.unlinkSync(wasmPath);

	const loaderTemplate = fs.readFileSync(loaderTemplatePath, "utf8");
	const finalHtml = loaderTemplate
		.replace("$GODOT_CONFIG", JSON.stringify(godotConfig))
		.replace("$WASM_TARGET_FILE", JSON.stringify("index.wasm"))
		.replace("$WASM_PARTS_JSON", JSON.stringify(partNames))
		.replace("$WASM_TOTAL_SIZE", String(totalSize));

	fs.writeFileSync(exportHtml, finalHtml, "utf8");

	console.log(`[build-web-client] Client WASM SHA-256: ${sha256}`);
	for (const entry of fs.readdirSync(publicDir).sort()) {
		const full = path.join(publicDir, entry);
		const size = fs.statSync(full).size;
		console.log(`  - public/${entry}: ${size.toLocaleString()} bytes`);
		if (size > CF_ASSET_LIMIT) {
			throw new Error(`Asset ${entry} exceeds 25 MiB Cloudflare Static Asset limit`);
		}
	}
	console.log("[build-web-client] Build complete.");
}

main();
