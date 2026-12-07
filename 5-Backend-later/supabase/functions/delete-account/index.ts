import { createClient, type User } from "https://esm.sh/@supabase/supabase-js@2";
import * as jose from "https://deno.land/x/jose@v5.2.0/index.ts";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...cors, "Content-Type": "application/json" },
  });
}

function requiredEnv(name: string): string {
  const value = Deno.env.get(name);
  if (!value) throw new Error(`Missing environment variable: ${name}`);
  return value;
}

function adminClient() {
  return createClient(
    requiredEnv("SUPABASE_URL"),
    requiredEnv("SUPABASE_SERVICE_ROLE_KEY"),
  );
}

async function requireUser(req: Request): Promise<User> {
  const authorization = req.headers.get("Authorization");
  if (!authorization) throw json({ error: "not_signed_in" }, 401);

  const client = createClient(
    requiredEnv("SUPABASE_URL"),
    requiredEnv("SUPABASE_ANON_KEY"),
    { global: { headers: { Authorization: authorization } } },
  );

  const { data, error } = await client.auth.getUser();
  if (error || !data.user) throw json({ error: "not_signed_in" }, 401);
  return data.user;
}

async function appleClientSecret(clientId: string): Promise<string> {
  const privateKey = requiredEnv("APPLE_PRIVATE_KEY").replace(/\\n/g, "\n");
  const key = await jose.importPKCS8(privateKey, "ES256");

  return new jose.SignJWT({})
    .setProtectedHeader({ alg: "ES256", kid: requiredEnv("APPLE_KEY_ID") })
    .setIssuer(requiredEnv("APPLE_TEAM_ID"))
    .setIssuedAt()
    .setExpirationTime("5m")
    .setAudience("https://appleid.apple.com")
    .setSubject(clientId)
    .sign(key);
}

function checkError(
  error: { message: string } | null,
  operation: string,
): void {
  if (error) throw new Error(`${operation}: ${error.message}`);
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);

  try {
    const user = await requireUser(req);
    const body = await req.json().catch(() => null);
    if (body?.user_id !== user.id) return json({ error: "account_mismatch" }, 403);
    const admin = adminClient();

    const { data: appleToken, error: lookupError } = await admin
      .from("apple_tokens")
      .select("refresh_token")
      .eq("user_id", user.id)
      .maybeSingle();
    checkError(lookupError, "Look up Apple refresh token");

    const hasAppleIdentity = user.identities?.some((identity) => identity.provider === "apple") ||
      user.app_metadata.provider === "apple" ||
      (Array.isArray(user.app_metadata.providers) && user.app_metadata.providers.includes("apple"));
    if (hasAppleIdentity && !appleToken?.refresh_token) {
      return json({ error: "apple_reauthorization_required" }, 409);
    }

    if (appleToken?.refresh_token) {
      const clientId = requiredEnv("APPLE_CLIENT_ID");
      const response = await fetch("https://appleid.apple.com/auth/revoke", {
        method: "POST",
        headers: { "Content-Type": "application/x-www-form-urlencoded" },
        body: new URLSearchParams({
          client_id: clientId,
          client_secret: await appleClientSecret(clientId),
          token: appleToken.refresh_token,
          token_type_hint: "refresh_token",
        }),
      });

      if (!response.ok) {
        console.error("Apple token revocation failed", response.status);
        return json({ error: "apple_revoke_failed" }, 502);
      }
    }

    const { error: hostedLinksError } = await admin
      .from("co_parent_links")
      .delete()
      .eq("host_id", user.id);
    checkError(hostedLinksError, "Delete hosted co-parent links");

    const { error: guestLinksError } = await admin
      .from("co_parent_links")
      .update({ guest_left_at: new Date().toISOString() })
      .eq("guest_id", user.id)
      .is("revoked_at", null)
      .is("guest_left_at", null);
    checkError(guestLinksError, "End active guest co-parent links");

    const { error: deviceTokensError } = await admin
      .from("device_tokens")
      .delete()
      .eq("user_id", user.id);
    checkError(deviceTokensError, "Delete device tokens");

    const { error: redeemAttemptsError } = await admin
      .from("redeem_attempts")
      .delete()
      .eq("user_id", user.id);
    checkError(redeemAttemptsError, "Delete redeem attempts");

    // The Apple token row cascades with auth.users. Keep it available if auth deletion fails.
    const { error: deleteUserError } = await admin.auth.admin.deleteUser(user.id);
    checkError(deleteUserError, "Delete auth user");

    return json({ ok: true });
  } catch (error) {
    if (error instanceof Response) return error;
    console.error("delete-account failed", error);
    return json({ error: "account_deletion_failed" }, 500);
  }
});
