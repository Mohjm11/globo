// POST { authorization_code } right after Sign in with Apple.
// Exchanges the one-time code for a refresh token and stores it server-side so the account can be
// REVOKED on deletion (Apple App Store Review 5.1.1(v)).
import { adminClient, appleClientSecret, cors, json, requireUser } from "../_shared/common.ts";

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const user = await requireUser(req);
    const { authorization_code } = await req.json();
    if (!authorization_code) return json({ error: "missing_code" }, 400);

    const res = await fetch("https://appleid.apple.com/auth/token", {
      method: "POST",
      headers: { "Content-Type": "application/x-www-form-urlencoded" },
      body: new URLSearchParams({
        client_id: Deno.env.get("APPLE_CLIENT_ID")!,
        client_secret: await appleClientSecret(),
        code: authorization_code,
        grant_type: "authorization_code",
      }),
    });
    const body = await res.json();
    if (!res.ok || !body.refresh_token) return json({ error: "apple_exchange_failed", detail: body }, 400);

    const { error } = await adminClient().from("apple_tokens")
      .upsert({ user_id: user.id, refresh_token: body.refresh_token });
    if (error) return json({ error: error.message }, 500);
    return json({ ok: true });
  } catch (e) {
    if (e instanceof Response) return e;
    return json({ error: String(e) }, 500);
  }
});
