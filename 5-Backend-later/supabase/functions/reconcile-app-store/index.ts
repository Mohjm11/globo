import { cors, json, requireUser } from "../_shared/common.ts";
import {
  appStore, currentLineage, isInvalidPayload, normalize, record, InvalidApplePayload,
} from "../_shared/app-store.ts";

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);

  let store;
  let proof;
  let userId: string;
  try {
    userId = (await requireUser(req)).id.toLowerCase();
    const body = await req.json().catch(() => null);
    const signed = body?.signedTransaction;
    if (typeof signed !== "string" || !signed || signed.length > 48_000) throw new InvalidApplePayload();
    if (body.userId !== userId) return json({ error: "account_changed" }, 409);
    store = appStore();
    proof = normalize(store, await store.proofVerifier.verifyAndDecodeTransaction(signed));
    if (!proof) return json({ error: "unsupported_purchase" }, 400);
    if (proof.accountToken && proof.accountToken !== userId) {
      return json({ error: "purchase_already_linked" }, 409);
    }
  } catch (error) {
    if (error instanceof Response) return error;
    if (isInvalidPayload(error)) return json({ error: "invalid_apple_payload" }, 400);
    console.error("App Store proof verification failed", error instanceof Error ? error.message : "unknown error");
    return json({ error: "reconciliation_unavailable" }, 503);
  }

  try {
    const history = await currentLineage(store, proof);
    if (history.some((purchase) => purchase.accountToken && purchase.accountToken !== userId)) {
      return json({ error: "purchase_already_linked" }, 409);
    }
    const result = await record(store, null, history, userId);
    if (result === "purchase_already_linked") return json({ error: result }, 409);
    return json({ ok: true });
  } catch (error) {
    console.error("App Store reconciliation failed", error instanceof Error ? error.message : "unknown error");
    return json({ error: "reconciliation_unavailable" }, 503);
  }
});
