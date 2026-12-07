// Shared helpers for the edge functions.
import { createClient, type SupabaseClient, type User } from "npm:@supabase/supabase-js@2.120.0";
import * as jose from "npm:jose@5.2.0";

export const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store" },
  });

export const isUUID = (value: unknown): value is string =>
  typeof value === "string" && /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(value);

// These endpoints have native iOS and server-to-server callers only.
export function serveJSON(
  maxBytes: number,
  handler: (req: Request, body: Record<string, unknown>) => Promise<Response>,
) {
  return async (req: Request): Promise<Response> => {
    if (req.headers.has("Origin")) return json({ error: "origin_not_allowed" }, 403);
    if (req.method !== "POST") {
      const response = json({ error: "method_not_allowed" }, 405);
      response.headers.set("Allow", "POST");
      return response;
    }
    const type = req.headers.get("Content-Type")?.split(";")[0].trim().toLowerCase();
    if (type !== "application/json") return json({ error: "unsupported_media_type" }, 415);
    const length = req.headers.get("Content-Length");
    if (length !== null && (!/^\d+$/.test(length) || Number(length) > maxBytes)) {
      return json({ error: "body_too_large" }, 413);
    }

    const reader = req.body?.getReader();
    if (!reader) return json({ error: "invalid_json" }, 400);
    const buffer = new Uint8Array(maxBytes);
    let offset = 0;
    let body: unknown;
    let expired = false;
    const deadline = setTimeout(() => {
      expired = true;
      void reader.cancel().catch(() => {});
    }, 5_000);
    try {
      while (true) {
        const { done, value } = await reader.read();
        if (expired) return json({ error: "body_timeout" }, 408);
        if (done) break;
        if (value.byteLength > maxBytes - offset) {
          void reader.cancel().catch(() => {});
          return json({ error: "body_too_large" }, 413);
        }
        buffer.set(value, offset);
        offset += value.byteLength;
      }
      body = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(buffer.subarray(0, offset)));
    } catch {
      return json({ error: "invalid_json" }, 400);
    } finally {
      clearTimeout(deadline);
      reader.releaseLock();
    }
    if (!body || typeof body !== "object" || Array.isArray(body)) {
      return json({ error: "invalid_json" }, 400);
    }
    try {
      return await handler(req, body as Record<string, unknown>);
    } catch (error) {
      if (error instanceof Response) return error;
      console.error("Edge request failed");
      return json({ error: "service_unavailable" }, 503);
    }
  };
}

const backendFetch: typeof fetch = (input, init) => {
  const deadline = AbortSignal.timeout(10_000);
  const signal = init?.signal ?? (input instanceof Request ? input.signal : undefined);
  return fetch(input, { ...init, signal: signal ? AbortSignal.any([signal, deadline]) : deadline });
};

export function adminClient(): SupabaseClient {
  return createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
    global: { fetch: backendFetch },
    auth: { autoRefreshToken: false, persistSession: false, detectSessionInUrl: false },
  });
}

/** Client that acts AS the caller (so RPCs see auth.uid()). */
export function userClient(req: Request): SupabaseClient {
  return createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!, {
    global: { fetch: backendFetch, headers: { Authorization: req.headers.get("Authorization")! } },
    auth: { autoRefreshToken: false, persistSession: false, detectSessionInUrl: false },
  });
}

export async function requireUser(req: Request): Promise<User> {
  const token = req.headers.get("Authorization")?.match(/^Bearer ([^\s]+)$/i)?.[1];
  if (!token) throw json({ error: "not_signed_in" }, 401);
  const { data, error } = await userClient(req).auth.getUser(token);
  if (error && (!error.status || error.status === 429 || error.status >= 500)) {
    throw json({ error: "auth_unavailable" }, 503);
  }
  if (error || !data.user) throw json({ error: "not_signed_in" }, 401);
  return data.user;
}

/** Apple "client secret" = a short-lived ES256 JWT signed with your .p8 key. */
export async function appleClientSecret(): Promise<string> {
  const key = await jose.importPKCS8(Deno.env.get("APPLE_PRIVATE_KEY")!.replace(/\\n/g, "\n"), "ES256");
  return await new jose.SignJWT({})
    .setProtectedHeader({ alg: "ES256", kid: Deno.env.get("APPLE_KEY_ID")! })
    .setIssuer(Deno.env.get("APPLE_TEAM_ID")!)
    .setIssuedAt()
    .setExpirationTime("5m")
    .setAudience("https://appleid.apple.com")
    .setSubject(Deno.env.get("APPLE_CLIENT_ID")!) // your app's bundle ID
    .sign(key);
}

export { jose };
