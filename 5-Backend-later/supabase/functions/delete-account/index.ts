import { adminClient, appleClientSecret, isUUID, json, requireUser, serveJSON } from "../_shared/common.ts";

function checkError(
  error: unknown,
  operation: string,
): void {
  if (error) throw new Error(operation);
}

Deno.serve(serveJSON(2_048, async (req, body) => {

  let appleRevoked = false;
  let release: (() => Promise<void>) | undefined;
  try {
    if (!isUUID(body.user_id) || !isUUID(body.receipt_id) ||
        (body.status_only !== undefined && typeof body.status_only !== "boolean")) {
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

    const leaseId = crypto.randomUUID();
    const { data: claimed, error: claimError } = await admin.rpc("claim_account_deletion", {
      p_target: user.id, p_lease: leaseId,
    });
    checkError(claimError, "Claim account deletion");
    if (!claimed) return json({ error: "account_deletion_retry" }, 409);
    release = async () => {
      await admin.rpc("release_account_deletion", { p_target: user.id, p_lease: leaseId });
    };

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
      const clientId = Deno.env.get("APPLE_CLIENT_ID")!;
      const response = await fetch("https://appleid.apple.com/auth/revoke", {
        method: "POST",
        signal: AbortSignal.timeout(8_000),
        headers: { "Content-Type": "application/x-www-form-urlencoded" },
        body: new URLSearchParams({
          client_id: clientId,
          client_secret: await appleClientSecret(),
          token: appleToken.refresh_token,
          token_type_hint: "refresh_token",
        }),
      });

      await response.body?.cancel();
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
    if (deleteUserError) {
      // A parallel retry may already have committed the auth deletion and receipts.
      const { data: completed, error } = await admin.from("account_deletion_receipts")
        .select("id").eq("id", body.receipt_id).eq("target_id", user.id)
        .not("completed_at", "is", null).maybeSingle();
      checkError(error, "Confirm deletion");
      if (!completed) throw new Error("Delete auth user");
    }

    return json({ ok: true });
  } catch (error) {
    if (error instanceof Response) return error;
    console.error("Account deletion failed");
    return json({ error: appleRevoked ? "apple_revoked_account_deletion_pending" : "account_deletion_retry" }, 503);
  } finally {
    try {
      await release?.();
    } catch {
      // The lease expires and a retry can resume from the revocation checkpoint.
    }
  }
}));
