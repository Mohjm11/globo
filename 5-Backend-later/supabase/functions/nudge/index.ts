// POST { link_id, kind }. Records the nudge via the RPC (cooldown + rules enforced in SQL),
// then sends an APNs push to the partner's devices. Preset messages only.
import { adminClient, cors, json, jose, requireUser, userClient } from "../_shared/common.ts";

const MESSAGES: Record<string, string> = {
  missesYou: "Your blob misses you!",
  cheer: "You've got this!",
  wakeUp: "Wake up, blob is sleepy…",
  proud: "So proud of our blob!",
};

async function apnsJWT(): Promise<string> {
  const key = await jose.importPKCS8(Deno.env.get("APNS_PRIVATE_KEY")!.replace(/\\n/g, "\n"), "ES256");
  return await new jose.SignJWT({})
    .setProtectedHeader({ alg: "ES256", kid: Deno.env.get("APNS_KEY_ID")! })
    .setIssuer(Deno.env.get("APPLE_TEAM_ID")!)
    .setIssuedAt()
    .sign(key);
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const user = await requireUser(req);
    const { link_id, kind } = await req.json();
    if (!MESSAGES[kind]) return json({ error: "bad_kind" }, 400);

    const { error } = await userClient(req).rpc("send_nudge", { p_link: link_id, p_kind: kind });
    if (error) return json({ error: error.message }, 400);

    const admin = adminClient();
    const { data: link } = await admin.from("co_parent_links").select("host_id, guest_id").eq("id", link_id).single();
    const partner = link!.host_id === user.id ? link!.guest_id : link!.host_id;
    if (!partner) return json({ ok: true, pushed: 0 });
    const { data: tokens } = await admin.from("device_tokens").select("token").eq("user_id", partner);

    const host = Deno.env.get("APNS_SANDBOX") === "true" ? "api.sandbox.push.apple.com" : "api.push.apple.com";
    const jwt = await apnsJWT();
    let pushed = 0;
    for (const { token } of tokens ?? []) {
      const res = await fetch(`https://${host}/3/device/${token}`, {
        method: "POST",
        headers: {
          authorization: `bearer ${jwt}`,
          "apns-topic": Deno.env.get("APPLE_CLIENT_ID")!, // bundle ID
          "apns-push-type": "alert",
        },
        body: JSON.stringify({ aps: { alert: { title: "Blob", body: MESSAGES[kind] }, sound: "default" } }),
      });
      if (res.status === 410) await admin.from("device_tokens").delete().eq("token", token);
      if (res.ok) pushed++;
    }
    return json({ ok: true, pushed });
  } catch (e) {
    if (e instanceof Response) return e;
    return json({ error: String(e) }, 500);
  }
});
