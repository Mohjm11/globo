// A database outbox commits the nudge and its delivery targets together.
import { adminClient, serveJSON, isUUID, json, jose, requireUser, userClient } from "../_shared/common.ts";

const messages = new Map([
  ["missesYou", "Your blob misses you!"],
  ["cheer", "You've got this!"],
  ["wakeUp", "Wake up, blob is sleepy…"],
  ["proud", "So proud of our blob!"],
]);

async function apnsJWT(): Promise<string> {
  const key = await jose.importPKCS8(Deno.env.get("APNS_PRIVATE_KEY")!.replace(/\\n/g, "\n"), "ES256");
  return await new jose.SignJWT({})
    .setProtectedHeader({ alg: "ES256", kid: Deno.env.get("APNS_KEY_ID")! })
    .setIssuer(Deno.env.get("APPLE_TEAM_ID")!)
    .setIssuedAt()
    .sign(key);
}

interface Delivery {
  id: string;
  token: string;
  environment: "development" | "production";
  lease_until: string;
}

async function deliver(event: string, kind: string, sender: string | null): Promise<boolean> {
  const message = messages.get(kind);
  if (!message) throw new Error("Unknown stored nudge");
  const admin = adminClient();
  const { data: deliveries, error: claimError } = await admin.rpc("claim_nudge_deliveries", {
    p_event: event, p_sender: sender,
  });
  if (claimError) throw claimError;
  const jwt = deliveries?.length ? await apnsJWT() : null;
  const results = await Promise.allSettled((deliveries ?? []).map(async (delivery: Delivery) => {
    const host = delivery.environment === "development" ? "api.sandbox.push.apple.com" : "api.push.apple.com";
    let status = 503;
    try {
      const result = await fetch(`https://${host}/3/device/${delivery.token}`, {
        method: "POST",
        signal: AbortSignal.timeout(8_000),
        headers: {
          authorization: `bearer ${jwt}`,
          "apns-topic": Deno.env.get("APPLE_CLIENT_ID")!,
          "apns-push-type": "alert",
          "apns-id": delivery.id,
          "apns-expiration": "0",
        },
        body: JSON.stringify({ aps: { alert: { title: "Blob", body: message }, sound: "default" } }),
      });
      status = result.status;
      await result.body?.cancel();
    } catch {
      // Release the lease for retry if the transport failed.
    }
    const { error } = await admin.rpc("finish_nudge_delivery", {
      p_delivery: delivery.id, p_lease: delivery.lease_until, p_status: status,
    });
    return !!error || (status !== 200 && status !== 410);
  }));
  const retry = results.some((result) => result.status === "rejected" || result.value);

  const { count, error: pendingError } = await admin.from("nudge_deliveries")
    .select("id", { count: "exact", head: true })
    .eq("nudge_id", event).is("finished_at", null);
  if (pendingError) throw pendingError;
  return retry || (count ?? 0) > 0;
}

async function drain() {
  const admin = adminClient();
  const { error: pruneError } = await admin.rpc("prune_abuse_windows");
  if (pruneError) throw pruneError;
  const { data, error } = await admin.rpc("pending_nudge_events");
  if (error) throw error;
  const results = await Promise.allSettled((data ?? []).map(
    (nudge: { id: string; kind: string }) => deliver(nudge.id, nudge.kind, null),
  ));
  const pending = results.filter((result) => result.status === "rejected" || result.value).length;
  return json({ pending }, pending ? 503 : 200);
}

Deno.serve(serveJSON(2_048, async (req, body) => {
  let recorded = false;
  try {
    const scheduler = Deno.env.get("NUDGE_WORKER_SECRET");
    if (scheduler && req.headers.get("x-nudge-worker-secret") === scheduler) return await drain();
    const user = await requireUser(req);
    if (typeof body.kind !== "string" || !messages.has(body.kind)) return json({ error: "bad_kind" }, 400);
    if (!isUUID(body.link_id)) return json({ error: "invalid_link" }, 400);

    if (body.request_id !== undefined && !isUUID(body.request_id)) {
      return json({ error: "invalid_nudge_request" }, 400);
    }

    const { data: event, error: insertError } = await userClient(req).rpc("send_nudge", {
      p_link: body.link_id, p_kind: body.kind, p_request: body.request_id ?? null,
    });
    if (insertError) {
      if (insertError.message === "nudge_cooldown") return json({ error: "nudge_cooldown" }, 429);
      if (insertError.message === "not_found") return json({ error: "not_found" }, 404);
      if (insertError.message === "not_active") return json({ error: "not_active" }, 409);
      throw insertError;
    }
    recorded = true;
    return await deliver(event, body.kind, user.id)
      ? json({ error: "nudge_recorded_push_pending" }, 503)
      : json({ ok: true });
  } catch (error) {
    if (error instanceof Response) return error;
    console.error("Nudge processing failed");
    return json({ error: recorded ? "nudge_recorded_push_pending" : "nudge_unavailable" }, 503);
  }
}));
