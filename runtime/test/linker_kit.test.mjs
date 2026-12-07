import test from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { linkWorkersWasm } from "../bin/godot-workers-link.mjs";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const repoRoot = path.resolve(__dirname, "../..");
const kitDir = path.join(repoRoot, "godot/bin/linker-kit");
const fixtureC = path.join(__dirname, "fixtures/static_ext_math.c");

test("prebuilt linker kit manifest is well-formed when present", (t) => {
	const manifestPath = path.join(kitDir, "linker_kit.json");
	if (!fs.existsSync(manifestPath)) {
		t.skip("Prebuilt linker-kit not found at godot/bin/linker-kit");
		return;
	}
	const manifest = JSON.parse(fs.readFileSync(manifestPath, "utf8"));
	assert.equal(manifest.schemaVersion, 1);
	assert.equal(manifest.platform, "workers");
	assert.equal(manifest.arch, "wasm32");
	assert.ok(Array.isArray(manifest.libs) && manifest.libs.length > 0);
	for (const relLib of manifest.libs) {
		assert.ok(fs.existsSync(path.join(kitDir, relLib)), `Missing kit archive: ${relLib}`);
	}
	assert.ok(fs.existsSync(path.join(kitDir, manifest.includeDir, "gdextension_interface.h")));
	assert.ok(fs.existsSync(path.join(kitDir, manifest.includeDir, "godot_workers_gdextension.h")));
});

test("prebuilt .a linker kit links a static GDExtension and exposes it to GDScript", async (t) => {
	if (process.env.TEST_LINKER_KIT !== "1") {
		t.skip("Set TEST_LINKER_KIT=1 to run the full Emscripten link integration test");
		return;
	}
	if (!fs.existsSync(path.join(kitDir, "linker_kit.json"))) {
		t.skip("Prebuilt linker-kit not found at godot/bin/linker-kit");
		return;
	}

	const workDir = fs.mkdtempSync(path.join(repoRoot, ".linker-kit-test-"));
	try {
		const extObj = path.join(workDir, "static_ext_math.o");
		const extLib = path.join(workDir, "libstatic_ext_math.a");
		const manifest = JSON.parse(fs.readFileSync(path.join(kitDir, "linker_kit.json"), "utf8"));
		const ccflags = (manifest.ccflags || []).map((f) => {
			const m = f.match(/^(-s[A-Z0-9_]+=)'(.*)'$/);
			return m ? `${m[1]}${m[2]}` : f;
		});

		// 1. Compile the static GDExtension archive (same artifact format as Rust `staticlib` .a).
		execFileSync("emcc", ["-c", "-O2", `-I${path.join(kitDir, "include")}`, ...ccflags, fixtureC, "-o", extObj], {
			stdio: "inherit",
		});
		execFileSync("emar", ["rcs", extLib, extObj], { stdio: "inherit" });

		// 2. Link against the prebuilt Godot Workers linker kit (no Godot C++ compilation).
		const outPrefix = path.join(workDir, "godot_workers");
		const linked = linkWorkersWasm({
			kit: kitDir,
			exts: [{ name: "static_ext_math", symbol: "static_ext_math_init", libPath: extLib }],
			extraLibs: [],
			out: outPrefix,
			keepTemp: false,
		});
		assert.ok(fs.existsSync(linked.outJs), "linked JS glue should exist");
		assert.ok(fs.existsSync(linked.outWasm), "linked WASM should exist");

		// 3. Instantiate the linked WASM module in Node and invoke StaticExtMath from GDScript.
		const wasmBytes = fs.readFileSync(linked.outWasm);
		const wasmModule = await WebAssembly.compile(wasmBytes);
		const { default: createGodotWorkers } = await import(pathToFileURL(linked.outJs).href);

		if (typeof globalThis.self === "undefined") {
			globalThis.self = globalThis;
		}
		if (typeof globalThis.self.location === "undefined") {
			globalThis.self.location = { href: "https://worker.local/" };
		}

		const mod = await createGodotWorkers({
			instantiateWasm(imports, receiveInstance) {
				WebAssembly.instantiate(wasmModule, imports).then((instance) => {
					receiveInstance(instance, wasmModule);
				});
				return {};
			},
		});

		assert.equal(mod._godot_workers_init(), 0, "godot_workers_init should succeed");

		const gdscript = [
			"extends RefCounted",
			"func fetch(req: CFRequest) -> CFResponse:",
			'\tvar exists := ClassDB.class_exists(&"StaticExtMath")',
			'\tvar sum := StaticExtMath.add(19, 23)',
			'\treturn CFResponse.json({"exists": exists, "sum": sum})',
			"",
		].join("\n");

		assert.equal(
			mod.ccall("godot_workers_load_gdscript", "number", ["string"], [gdscript]),
			0,
			"godot_workers_load_gdscript should succeed"
		);

		const ptr = mod.ccall(
			"godot_workers_call_fetch",
			"number",
			["string", "string", "string"],
			["GET", "https://example.test/math", ""]
		);
		const raw = mod.UTF8ToString(ptr);
		mod._godot_workers_free_str(ptr);

		const res = JSON.parse(raw);
		assert.equal(res.status, 200);
		const body = JSON.parse(res.body);
		assert.deepEqual(body, { exists: true, sum: 42 });
	} finally {
		fs.rmSync(workDir, { recursive: true, force: true });
	}
});
