// POST (no body). Deletes ALL of the caller's cloud data and the auth user, and revokes the
// Sign in with Apple token if there is one. The app wipes local data only after this succeeds.
import { adminClient, appleClientSecret, cors, json, requireUser } from "../_shared/common.ts";

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const user = await requireUser(req);
    const admin = adminClient();

    // 1) Revoke Apple token (if the user signed in with Apple)
    const { data: tok } = await admin.from("apple_tokens").select("refresh_token").eq("user_id", user.id).maybeSingle();
    if (tok?.refresh_token) {
      const res = await fetch("https://appleid.apple.com/auth/revoke", {
        method: "POST",
        headers: { "Content-Type": "application/x-www-form-urlencoded" },
        body: new URLSearchParams({
          client_id: Deno.env.get("APPLE_CLIENT_ID")!,
          client_secret: await appleClientSecret(),
          token: tok.refresh_token,
          token_type_hint: "refresh_token",
        }),
      });
      if (!res.ok) return json({ error: "apple_revoke_failed" }, 502); // fail closed: nothing deleted yet
    }

    // 2) Co-Parenting data. Hosted links (and their shared blob) are deleted; guest links are ended.
    await admin.from("co_parent_links").delete().eq("host_id", user.id);
    await admin.from("co_parent_links").update({ guest_left_at: new Date().toISOString() })
      .eq("guest_id", user.id).is("revoked_at", null).is("guest_left_at", null);
    await admin.from("device_tokens").delete().eq("user_id", user.id);
    await admin.from("redeem_attempts").delete().eq("user_id", user.id);
    await admin.from("apple_tokens").delete().eq("user_id", user.id);

    // 3) The auth user itself (cascades profiles)
    const { error } = await admin.auth.admin.deleteUser(user.id);
    if (error) return json({ error: error.message }, 500);
    return json({ ok: true });
  } catch (e) {
    if (e instanceof Response) return e;
    return json({ error: String(e) }, 500);
  }
});
