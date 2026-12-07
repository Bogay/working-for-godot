import { describe, it } from "node:test";
import assert from "node:assert/strict";
import { authPresets, signJwt, verifyJwt } from "../src/auth.js";

const SECRET = "super-secret-edge-key-for-tests";

describe("authPresets", () => {
	it("none() allows guest requests without credentials", async () => {
		const auth = authPresets.none();
		const res = await auth.verify(new Request("https://example.com/room/1"), {});
		assert.deepEqual(res, { ok: true, identity: null });
	});

	it("jwt() verifies valid Bearer token and rejects tampered or expired tokens", async () => {
		const auth = authPresets.jwt({ secretEnv: "JWT_SECRET" });
		const env = { JWT_SECRET: SECRET };

		const validToken = await signJwt({ sub: "user-42", name: "Alice", role: "player" }, SECRET, 60);
		const okRes = await auth.verify(
			new Request("https://example.com/room/arena-1", {
				headers: { Authorization: `Bearer ${validToken}` },
			}),
			env
		);
		assert.equal(okRes.ok, true);
		assert.equal(okRes.identity.sub, "user-42");
		assert.equal(okRes.identity.name, "Alice");

		// Tampered token rejected
		const tampered = validToken.slice(0, -2) + (validToken.endsWith("aa") ? "bb" : "aa");
		const badRes = await auth.verify(
			new Request("https://example.com/room/arena-1", {
				headers: { Authorization: `Bearer ${tampered}` },
			}),
			env
		);
		assert.equal(badRes.ok, false);
		assert.equal(badRes.status, 401);

		// Expired token rejected
		const expiredToken = await signJwt({ sub: "user-42" }, SECRET, -10);
		const expRes = await auth.verify(
			new Request("https://example.com/room/arena-1", {
				headers: { Authorization: `Bearer ${expiredToken}` },
			}),
			env
		);
		assert.equal(expRes.ok, false);
		assert.equal(expRes.status, 401);
	});

	it("jwt() extracts token from Cookie and ?token= query param", async () => {
		const auth = authPresets.jwt({ secretEnv: "JWT_SECRET", cookieName: "sid", queryParam: "t" });
		const env = { JWT_SECRET: SECRET };
		const token = await signJwt({ sub: "u-99", name: "Bob" }, SECRET, 60);

		const cookieRes = await auth.verify(
			new Request("https://example.com/room/a", {
				headers: { Cookie: `theme=dark; sid=${encodeURIComponent(token)}` },
			}),
			env
		);
		assert.equal(cookieRes.ok, true);
		assert.equal(cookieRes.identity.name, "Bob");

		const queryRes = await auth.verify(new Request(`https://example.com/room/a?t=${token}`), env);
		assert.equal(queryRes.ok, true);
		assert.equal(queryRes.identity.sub, "u-99");

		const missingRes = await auth.verify(new Request("https://example.com/room/a"), env);
		assert.equal(missingRes.ok, false);
		assert.equal(missingRes.status, 401);
	});

	it("custom() wraps user verifier cleanly", async () => {
		const auth = authPresets.custom(async (req) => {
			const key = req.headers.get("X-Api-Key");
			return key === "ok-key" ? { user_id: "bot-1" } : null;
		});

		const ok = await auth.verify(new Request("https://example.com", { headers: { "X-Api-Key": "ok-key" } }), {});
		assert.deepEqual(ok, { ok: true, identity: { user_id: "bot-1" } });

		const fail = await auth.verify(new Request("https://example.com"), {});
		assert.equal(fail.ok, false);
		assert.equal(fail.status, 401);
	});

	it("verifyJwt rejects malformed tokens safely", async () => {
		assert.equal(await verifyJwt("not-a-jwt", SECRET), null);
		assert.equal(await verifyJwt("", SECRET), null);
	});
});
