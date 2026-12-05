// App Store Server Notifications V2 endpoint (set this function's URL in App Store Connect).
// Keeps the host's Pro status correct even if the host never opens the app.
// The app tags purchases with appAccountToken = the user's Supabase UUID, so we can map them.
//
// SECURITY NOTE: this verifies the JWS signature with the leaf certificate in x5c and checks that the
// chain ends in the Apple Root CA - G3 (by SHA-256 fingerprint). For production, ALSO validate the
// full certificate chain (intermediate signed by root, leaf signed by intermediate), e.g. with
// Apple's app-store-server-library.
import { adminClient, cors, json, jose } from "../_shared/common.ts";

// SHA-256 of "Apple Root CA - G3" (DER), hex, lowercase. Verify against Apple's PKI page before relying on it.
const APPLE_ROOT_G3_SHA256 = "63343abfb89a6a03ebb57e9b3f5fa7be7c4f5c756f3017b3a8c488c3653e9179";

const b64ToBytes = (b64: string) => Uint8Array.from(atob(b64), (c) => c.charCodeAt(0));
async function sha256Hex(bytes: Uint8Array): Promise<string> {
  const d = new Uint8Array(await crypto.subtle.digest("SHA-256", bytes));
  return [...d].map((b) => b.toString(16).padStart(2, "0")).join("");
}

async function verifyJWS(jws: string): Promise<Record<string, any>> {
  const header = jose.decodeProtectedHeader(jws);
  const chain = (header.x5c ?? []) as string[];
  if (chain.length < 2) throw new Error("bad_chain");
  if ((await sha256Hex(b64ToBytes(chain[chain.length - 1]))) !== APPLE_ROOT_G3_SHA256) throw new Error("untrusted_root");
  const pem = `-----BEGIN CERTIFICATE-----\n${chain[0]}\n-----END CERTIFICATE-----`;
  const key = await jose.importX509(pem, "ES256");
  const { payload } = await jose.compactVerify(jws, key);
  return JSON.parse(new TextDecoder().decode(payload));
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const { signedPayload } = await req.json();
    const note = await verifyJWS(signedPayload);
    const txJWS = note.data?.signedTransactionInfo;
    if (!txJWS) return json({ ok: true });
    const tx = await verifyJWS(txJWS);

    const userId = tx.appAccountToken as string | undefined;
    if (!userId) return json({ ok: true, skipped: "no_account_token" });

    const admin = adminClient();
    const type = note.notificationType as string;

    if (type === "REFUND" || type === "REVOKE") {
      await admin.from("co_parent_links").update({ pro_revoked_at: new Date().toISOString() })
        .eq("host_id", userId).is("revoked_at", null).is("guest_left_at", null);
    } else if (["SUBSCRIBED", "DID_RENEW", "DID_CHANGE_RENEWAL_STATUS", "EXPIRED", "GRACE_PERIOD_EXPIRED", "ONE_TIME_CHARGE"].includes(type)) {
      const lifetime = tx.type === "Non-Consumable";
      const validUntil = tx.expiresDate ? new Date(tx.expiresDate).toISOString() : null;
      await admin.from("co_parent_links").update({
        host_pro_valid_until: validUntil, host_pro_lifetime: lifetime,
        host_pro_refreshed_at: new Date().toISOString(),
        ...(type === "EXPIRED" ? {} : { pro_revoked_at: null }),
      }).eq("host_id", userId).is("revoked_at", null).is("guest_left_at", null);
    }
    return json({ ok: true });
  } catch (e) {
    return json({ error: String(e) }, 400);
  }
});
