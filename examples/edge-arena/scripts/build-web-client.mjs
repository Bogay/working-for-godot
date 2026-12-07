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
const publicPlayDir = path.join(demoDir, "public", "play");
const tmpDir = path.join(repoDir, ".tmp");
const godotBin = path.join(repoDir, "bin", "godot");
const webTplZip = path.join(
	repoDir,
	"bin",
	"editor_data",
	"export_templates",
	"4.7.2.stable",
	"web_nothreads_release.zip"
);
const fetchTemplateScript = path.join(__dirname, "fetch-web-template.py");
const loaderTemplatePath = path.join(__dirname, "web_loader.html");

const CHUNK_SIZE = 16 * 1024 * 1024; // 16 MiB chunks (comfortably under 25 MiB asset cap)
const CF_ASSET_LIMIT = 25 * 1024 * 1024;

function runChecked(cmd, args, opts = {}) {
	const res = spawnSync(cmd, args, {
		stdio: "inherit",
		...opts,
	});
	if (res.error) {
		throw res.error;
	}
	if (res.status !== 0) {
		throw new Error(`Command failed (${res.status}): ${cmd} ${args.join(" ")}`);
	}
}

function collectFiles(dir) {
	const out = [];
	for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
		const full = path.join(dir, entry.name);
		if (entry.isDirectory()) {
			out.push(...collectFiles(full));
		} else if (entry.isFile()) {
			out.push(full);
		}
	}
	return out.sort();
}

function main() {
	fs.mkdirSync(tmpDir, { recursive: true });

	if (!fs.existsSync(webTplZip) || fs.statSync(webTplZip).size === 0) {
		console.log("[build-web-client] Fetching Godot 4.7.2 Web export template...");
		runChecked("python3", [fetchTemplateScript], { cwd: demoDir });
	} else {
		console.log("[build-web-client] Using cached Web export template:", webTplZip);
	}

	fs.rmSync(publicPlayDir, { recursive: true, force: true });
	fs.mkdirSync(publicPlayDir, { recursive: true });

	const exportHtml = path.join(publicPlayDir, "index.html");
	console.log("[build-web-client] Exporting Godot Web client to", publicPlayDir);
	runChecked(
		godotBin,
		[
			"--headless",
			"--path",
			clientDir,
			"--export-release",
			"Web",
			exportHtml,
		],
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

	const wasmPath = path.join(publicPlayDir, "index.wasm");
	if (!fs.existsSync(wasmPath)) {
		throw new Error(`Expected exported WASM at ${wasmPath}`);
	}

	const wasmBuf = fs.readFileSync(wasmPath);
	const totalSize = wasmBuf.byteLength;
	const sha256 = createHash("sha256").update(wasmBuf).digest("hex");

	const partNames = [];
	for (let offset = 0, idx = 0; offset < totalSize; offset += CHUNK_SIZE, idx++) {
		const slice = wasmBuf.subarray(offset, Math.min(offset + CHUNK_SIZE, totalSize));
		const partName = `index.wasm.part${String(idx).padStart(2, "0")}`;
		fs.writeFileSync(path.join(publicPlayDir, partName), slice);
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

	const publicDir = path.join(demoDir, "public");
	const allFiles = collectFiles(publicDir);
	console.log(`\n[build-web-client] Client WASM SHA-256: ${sha256}`);
	console.log("[build-web-client] Static Assets summary:");
	for (const file of allFiles) {
		const size = fs.statSync(file).size;
		const rel = path.relative(demoDir, file);
		const mib = (size / (1024 * 1024)).toFixed(2);
		console.log(`  - ${rel}: ${size.toLocaleString()} bytes (${mib} MiB)`);
		if (size > CF_ASSET_LIMIT) {
			throw new Error(`Asset ${rel} (${size} bytes) exceeds 25 MiB Cloudflare Static Asset limit`);
		}
	}
	console.log("[build-web-client] Build complete (all assets <= 25 MiB).");
}

main();
