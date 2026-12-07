// App Store Server Notifications V2. Apple authenticates via signedPayload.
import { cors, json } from "../_shared/common.ts";
import {
  appStore, isInvalidPayload, normalize, notificationId, record, signedField,
} from "../_shared/app-store.ts";

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);

  try {
    const signed = await signedField(req, "signedPayload");
    const store = appStore();
    const note = await store.verifier.verifyAndDecodeNotification(signed);
    const id = notificationId(note.notificationUUID);
    const txJWS = note.data?.signedTransactionInfo;
    const purchase = txJWS ? normalize(store, await store.verifier.verifyAndDecodeTransaction(txJWS)) : null;

    const result = await record(store, id, purchase ? [purchase] : []);
    return json({ ok: true, result });
  } catch (error) {
    if (isInvalidPayload(error)) return json({ error: "invalid_apple_payload" }, 400);
    console.error("App Store notification processing failed", error instanceof Error ? error.message : "unknown error");
    return json({ error: "notification_unavailable" }, 503);
  }
});
