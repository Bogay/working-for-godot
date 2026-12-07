# Workers Chat (Full-Stack GDScript)

A migration of Cloudflare's official `workers-chat-demo` to **full-stack GDScript** running on:
- **Server:** Headless Godot 4.7 WASM (`godot_workers.wasm`) inside Cloudflare Durable Objects via [`runtime`](../../runtime/src/index.js) (`defineGodotWorker`, `tickMs: 0` event-driven).
- **Client:** Godot 4 + [`addons/ui_router`](../ui-router/addons/ui_router) (`UiRouter`, `ChatRoomLocation`, `UsernameRoute` `ValueRoute`, `ChatStore`, `ComposerIsland`, `MessageFeedIsland`, `RosterIsland`).
- **Shared Models:** `shared/chat_message.gd` (`ChatMessage`) and `shared/chat_member.gd` (`ChatMember`) extending `DataClass`, mounted in both the Durable Object server and the Godot client.
- **Edge Auth:** Stateless HS256 JWT verification via `authPresets.jwt({ allowGuest: true })` at the Worker edge (`POST /api/login` mints a demo JWT; invalid tokens are rejected with HTTP 401 before waking the Durable Object; verified users get a `✓` badge and server-enforced username).

## Quickstart

```bash
# Configure local JWT secret (use `wrangler secret put JWT_SECRET` for production)
cp .dev.vars.example .dev.vars

# Build the chunked Godot Web client into public/
npm run build:client

# Run local Cloudflare Worker + Durable Object dev server
npm run dev

# Run full E2E test suite (edge JWT auth, verified + guest + late-join Godot clients, history replay)
npm test
```
