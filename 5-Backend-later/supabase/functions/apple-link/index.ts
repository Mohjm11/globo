// Exchange a one-time code and keep the Apple refresh token for account deletion.
import { adminClient, appleClientSecret, serveJSON, jose, json, requireUser } from "../_shared/common.ts";

const appleIssuer = "https://appleid.apple.com";
const appleKeys = jose.createRemoteJWKSet(new URL(appleIssuer + "/auth/keys"));

Deno.serve(serveJSON(8_192, async (req, body) => {

  try {
    const user = await requireUser(req);
    const appleIdentities = user.identities?.filter((identity) => identity.provider === "apple") ?? [];
    if (appleIdentities.length === 0) return json({ error: "apple_identity_required" }, 403);

    const code = body?.authorization_code;
    if (typeof code !== "string" || !code || code.length > 4096 || !/^[A-Za-z0-9._-]+$/.test(code)) {
      return json({ error: "missing_code" }, 400);
    }

    const clientId = Deno.env.get("APPLE_CLIENT_ID")!;
    const res = await fetch(appleIssuer + "/auth/token", {
      method: "POST",
      signal: AbortSignal.timeout(8_000),
      headers: { "Content-Type": "application/x-www-form-urlencoded" },
      body: new URLSearchParams({
        client_id: clientId,
        client_secret: await appleClientSecret(),
        code,
        grant_type: "authorization_code",
      }),
    });
    if (!res.ok) {
      await res.body?.cancel();
      return json({ error: "apple_exchange_failed" }, res.status >= 500 ? 503 : 400);
    }
    const tokens = await res.json();
    if (typeof tokens.refresh_token !== "string" || !tokens.refresh_token ||
        typeof tokens.id_token !== "string") return json({ error: "apple_exchange_failed" }, 400);

    const { payload } = await jose.jwtVerify(tokens.id_token, appleKeys, {
      issuer: appleIssuer, audience: clientId, algorithms: ["RS256"], requiredClaims: ["sub", "iat", "exp"],
    });
    if (!appleIdentities.some((identity) => payload.sub === (identity.identity_data?.sub ?? identity.id))) {
      return json({ error: "apple_identity_mismatch" }, 403);
    }

    const { data: linked, error } = await adminClient().rpc("store_apple_refresh_token", {
      p_user: user.id, p_token: tokens.refresh_token,
    });
    if (error || !linked) return json({ error: "apple_link_unavailable" }, 503);
    return json({ ok: true });
  } catch (error) {
    if (error instanceof Response) return error;
    if (error instanceof jose.errors.JWTClaimValidationFailed ||
        error instanceof jose.errors.JWSSignatureVerificationFailed ||
        error instanceof jose.errors.JWTExpired || error instanceof jose.errors.JWSInvalid ||
        error instanceof jose.errors.JOSEAlgNotAllowed) {
      return json({ error: "invalid_apple_identity_token" }, 400);
    }
    return json({ error: "apple_link_unavailable" }, 503);
  }
}));
