import { createClient, type User } from "npm:@supabase/supabase-js@2.120.0";
import * as jose from "npm:jose@5.2.0";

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

  let appleRevoked = false;
  try {
    const body = await req.json().catch(() => null);
    const uuid = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/;
    if (!uuid.test(body?.user_id ?? "") || !uuid.test(body?.receipt_id ?? "")) {
      return json({ error: "invalid_deletion_request" }, 400);
    }
    const admin = adminClient();
    const { data: receipt, error: receiptError } = await admin.from("account_deletion_receipts")
      .select("target_id, completed_at").eq("id", body.receipt_id).maybeSingle();
    checkError(receiptError, "Read deletion receipt");
    if (receipt?.target_id !== undefined && receipt.target_id !== body.user_id) {
      return json({ error: "account_mismatch" }, 403);
    }
    if (receipt?.completed_at) return json({ ok: true });
    if (body.status_only === true) return json({ error: "deletion_unconfirmed" }, 404);
    const user = await requireUser(req);
    if (body.user_id !== user.id) return json({ error: "account_mismatch" }, 403);
    if (!receipt) {
      const { data: created, error } = await admin.rpc("prepare_account_deletion", {
        p_receipt: body.receipt_id, p_target: user.id,
      });
      checkError(error, "Create deletion receipt");
      if (!created) return json({ error: "account_deletion_retry" }, 409);
    }

    const { data: appleToken, error: lookupError } = await admin
      .from("apple_tokens")
      .select("refresh_token, revoked_at")
      .eq("user_id", user.id)
      .maybeSingle();
    checkError(lookupError, "Look up Apple refresh token");

    const hasAppleIdentity = user.identities?.some((identity) => identity.provider === "apple") ||
      user.app_metadata.provider === "apple" ||
      (Array.isArray(user.app_metadata.providers) && user.app_metadata.providers.includes("apple"));
    if (hasAppleIdentity && !appleToken?.refresh_token) {
      return json({ error: "apple_reauthorization_required" }, 409);
    }

    appleRevoked = !!appleToken?.revoked_at;
    if (appleToken?.refresh_token && !appleRevoked) {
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
      appleRevoked = true;
      const { data: checkpoint, error: checkpointError } = await admin.from("apple_tokens")
        .update({ revoked_at: new Date().toISOString() })
        .eq("user_id", user.id).eq("refresh_token", appleToken.refresh_token)
        .select("user_id").maybeSingle();
      checkError(checkpointError, "Checkpoint Apple revocation");
      if (!checkpoint) return json({ error: "account_deletion_retry" }, 409);
    }

    // The auth deletion preserves hashed abuse windows, scrubs guest data and
    // cascades account rows in one database transaction.
    const { error: deleteUserError } = await admin.auth.admin.deleteUser(user.id);
    checkError(deleteUserError, "Delete auth user");

    return json({ ok: true });
  } catch (error) {
    if (error instanceof Response) return error;
    console.error("delete-account failed", error);
    return json({ error: appleRevoked ? "apple_revoked_account_deletion_pending" : "account_deletion_retry" }, 503);
  }
});
