const textEncoder = new TextEncoder();
const textDecoder = new TextDecoder();

function base64UrlEncode(bytes) {
	let binary = "";
	for (let i = 0; i < bytes.length; i++) {
		binary += String.fromCharCode(bytes[i]);
	}
	return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}

function base64UrlDecode(str) {
	const padded = str.replace(/-/g, "+").replace(/_/g, "/") + "=".repeat((4 - (str.length % 4)) % 4);
	const binary = atob(padded);
	const out = new Uint8Array(binary.length);
	for (let i = 0; i < binary.length; i++) {
		out[i] = binary.charCodeAt(i);
	}
	return out;
}

function parseCookie(cookieHeader, name) {
	if (!cookieHeader) {
		return "";
	}
	for (const part of cookieHeader.split(";")) {
		const idx = part.indexOf("=");
		if (idx === -1) continue;
		const k = part.slice(0, idx).trim();
		if (k === name) {
			return decodeURIComponent(part.slice(idx + 1).trim());
		}
	}
	return "";
}

async function importHmacKey(secret) {
	return crypto.subtle.importKey(
		"raw",
		textEncoder.encode(secret),
		{ name: "HMAC", hash: "SHA-256" },
		false,
		["sign", "verify"]
	);
}

/**
 * Signs an HS256 JWT using Web Crypto API (useful for login endpoints and tests).
 */
export async function signJwt(payload, secret, expiresInSec = 3600) {
	const now = Math.floor(Date.now() / 1000);
	const header = { alg: "HS256", typ: "JWT" };
	const claims = { iat: now, exp: now + expiresInSec, ...payload };

	const headerB64 = base64UrlEncode(textEncoder.encode(JSON.stringify(header)));
	const payloadB64 = base64UrlEncode(textEncoder.encode(JSON.stringify(claims)));
	const signingInput = `${headerB64}.${payloadB64}`;

	const key = await importHmacKey(secret);
	const sigBuf = await crypto.subtle.sign("HMAC", key, textEncoder.encode(signingInput));
	const sigB64 = base64UrlEncode(new Uint8Array(sigBuf));
	return `${signingInput}.${sigB64}`;
}

/**
 * Verifies an HS256 JWT using Web Crypto API. Returns decoded claims or null if invalid/expired.
 */
export async function verifyJwt(token, secret) {
	if (!token || !secret) {
		return null;
	}
	const parts = token.split(".");
	if (parts.length !== 3) {
		return null;
	}
	try {
		const [headerB64, payloadB64, sigB64] = parts;
		const header = JSON.parse(textDecoder.decode(base64UrlDecode(headerB64)));
		if (header?.alg !== "HS256") {
			return null;
		}
		const key = await importHmacKey(secret);
		const sigBytes = base64UrlDecode(sigB64);
		const valid = await crypto.subtle.verify(
			"HMAC",
			key,
			sigBytes,
			textEncoder.encode(`${headerB64}.${payloadB64}`)
		);
		if (!valid) {
			return null;
		}
		const claims = JSON.parse(textDecoder.decode(base64UrlDecode(payloadB64)));
		if (typeof claims.exp === "number" && Math.floor(Date.now() / 1000) >= claims.exp) {
			return null;
		}
		return claims;
	} catch (_) {
		return null;
	}
}

export const authPresets = {
	/** Open guest access — no authentication required. */
	none() {
		return {
			async verify() {
				return { ok: true, identity: null };
			},
		};
	},

	/**
	 * Stateless HS256 JWT verification at the Worker edge (before waking the Durable Object).
	 * Checks Authorization: Bearer, Cookie, or ?token= query param.
	 */
	jwt(options = {}) {
		const {
			secretEnv = "JWT_SECRET",
			cookieName = "session",
			queryParam = "token",
			allowGuest = false,
		} = options;

		return {
			async verify(request, env) {
				const secret = env?.[secretEnv];
				if (!secret) {
					return { ok: false, status: 500, error: `Missing auth secret binding: ${secretEnv}` };
				}

				let token = "";
				const authHdr = request.headers.get("Authorization") || "";
				if (authHdr.toLowerCase().startsWith("bearer ")) {
					token = authHdr.slice(7).trim();
				}
				if (!token && cookieName) {
					token = parseCookie(request.headers.get("Cookie"), cookieName);
				}
				if (!token && queryParam) {
					const url = new URL(request.url);
					token = url.searchParams.get(queryParam) || "";
				}

				if (!token) {
					if (allowGuest) {
						return { ok: true, identity: null };
					}
					return { ok: false, status: 401, error: "Unauthorized: missing token" };
				}

				const claims = await verifyJwt(token, secret);
				if (!claims) {
					return { ok: false, status: 401, error: "Unauthorized: invalid or expired token" };
				}
				return { ok: true, identity: claims };
			},
		};
	},

	/** Wraps a custom async (request, env) => identity | null verifier. */
	custom(verifyFn) {
		return {
			async verify(request, env) {
				const identity = await verifyFn(request, env);
				if (!identity) {
					return { ok: false, status: 401, error: "Unauthorized" };
				}
				return { ok: true, identity };
			},
		};
	},

	signJwt,
	verifyJwt,
};
