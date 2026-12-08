# Blob backend (Supabase free tier)

Co-Parenting on iOS. All rules (one guest slot, 30-minute single-use
codes, 5 guesses per 10 minutes, host approval, 7-day grace, freeze, 7-day cooldown, nudge cooldown) are
enforced in SQL (`schema.sql`). The app reads through RLS and calls RPCs for writes.

## Setup (about 30 minutes)
1. Create a project at supabase.com (free).
2. SQL editor: paste and run `schema.sql`.
3. Authentication > Providers:
   - Apple: enable; "Client IDs" = your app's bundle ID.
   - Google: enable; Client ID = your iOS OAuth client ID; turn on "Skip nonce checks" (needed for the
     Google iOS SDK flow used in the app).
4. Install the Supabase CLI, then from this folder: `supabase link` and `supabase functions deploy apple-link delete-account nudge`.
5. Secrets (`supabase secrets set KEY=value`):
   - `APPLE_CLIENT_ID` (bundle ID), `APPLE_TEAM_ID`, `APPLE_KEY_ID`, `APPLE_PRIVATE_KEY`
     (a Sign in with Apple key `.p8`, newlines as `\n`)
   - `APNS_KEY_ID`, `APNS_PRIVATE_KEY` (an APNs `.p8` key; can be the same key if enabled for both),
     The registered device environment selects the APNs endpoint.
6. Configure App Store verification and deploy the two functions below.
7. In the app, set the project URL and anon key in `BackendConfig.swift` and match the three `ProProduct` IDs in `AnswerIntent.swift`.
8. In Xcode, add the Push Notifications capability.

## App Store verification

Use a different Supabase project for Sandbox and Production. Run the SQL and set these secrets in each project.

| Secret | Value |
|---|---|
| `APP_STORE_ENVIRONMENT` | Exactly `Production` or `Sandbox` |
| `APPLE_CLIENT_ID` | App bundle ID, also used for Sign in with Apple |
| `APP_STORE_APPLE_ID` | Numeric App Store Connect app ID, required in Production |
| `APP_STORE_ROOT_CERTIFICATES` | Comma-separated base64 of trusted Apple root certificates in DER format |
| `APP_STORE_MONTHLY_PRODUCT_ID`, `APP_STORE_ANNUAL_PRODUCT_ID` | The two auto-renewable subscription IDs |
| `APP_STORE_LIFETIME_PRODUCT_ID` | The non-consumable lifetime purchase ID |
| `APP_STORE_API_ISSUER_ID`, `APP_STORE_API_KEY_ID`, `APP_STORE_API_PRIVATE_KEY` | App Store Connect In-App Purchase API credentials, separate from Sign in with Apple credentials. Encode key newlines as `\n`. |

Download the roots used by App Store signing chains (for example, Apple Root CA – G3) directly from
[Apple PKI](https://www.apple.com/certificateauthority/). Encode each downloaded DER file with
`openssl base64 -A -in AppleRootCA-G3.cer`. Update this list if Apple rotates its signing roots.
The Edge Runtime needs outbound access to Apple's OCSP responder and App Store Server API. Apple's library
checks the notification and nested transaction signatures, chains, and app identity. The server accepts only
the configured product IDs with their matching purchase types and excludes Family Sharing purchases.

From this directory, with the intended project linked:

```sh
supabase functions deploy app-store-notifications --no-verify-jwt
supabase functions deploy reconcile-app-store --no-verify-jwt
```

The two function-specific gateway settings also live in `supabase/config.toml`. Apple sends no Supabase
JWT or API key. Keep JWT verification off at the gateway for `app-store-notifications` and let the handler
authenticate each request with Apple's signed payload. The separate `reconcile-app-store` handler requires
an authenticated Supabase user and verifies the bearer with Supabase Auth before examining a StoreKit proof.
Keep the other functions' gateway settings as configured for those functions.

In App Store Connect → App Information → App Store Server Notifications, set the V2 Production and Sandbox URLs
to the matching projects' HTTPS `/functions/v1/app-store-notifications` endpoints. Use Apple's Request a Test
Notification API for each project and confirm delivery using Get Test Notification Status. Persistence and
temporary verification failures return HTTP 503 so Apple can retry. Check notification history after an
outage and replay any missed deliveries from Apple.

A purchase with an `appAccountToken` is associated with that cloud UUID. Notifications for tokenless
purchases are kept by original transaction ID. On sign-in, the app submits signed StoreKit transaction
proofs, and the server verifies current Apple history, including revocations, before claiming a lineage.
The first verified cloud account associated with a tokenless lineage keeps that association. Keep signed
StoreKit proofs private. After account deletion the association's UUID is cleared, while the claim marker
and Apple transaction identifiers remain reserved to prevent a purchase from being replayed onto a different
account. Handle account recovery through a reviewed support process.

## Upgrade an existing project

- Back up the database and apply `schema.sql` as the database owner during a maintenance window. The SQL
  runs in one transaction. Deploy the two functions and ship the compatible client together. Clients that
  still call the old invite and entitlement RPCs need the update.
- The upgrade invalidates legacy entitlement fields supplied by devices. Existing hosts regain verified
  access when their purchases are reconciled by the updated app or verified notifications arrive. Use Apple's
  notification history to backfill recent lifecycle events where needed.
- Before applying the unique guest index, review duplicate unended memberships. The migration keeps the first
  approved membership, or the earliest request when none were approved, and stamps `guest_left_at` on the
  others. It preserves their rows, blobs, and cooldown history. Guests retain copies already saved on device.
- Keep invite-attempt records for at least the current ten-minute rate-limit window. For example, periodically
  delete rows older than one day. Keep notification UUIDs for the entire replay horizon and retain transaction
  lineage records so a replay or older notification cannot recreate a claim or overwrite a newer refund.

## Verification

Run `tests/backend-security.sql` and `tests/link-lifecycle.sql` on a disposable PostgreSQL
database with the Supabase schema and `schema.sql` applied. They roll back their fixture data.
Run `tests/concurrency.sql` on that same disposable database with
`psql -v ON_ERROR_STOP=1 -v test_connection="$TEST_DATABASE_URL" -f tests/concurrency.sql`.
It opens independent transactions through dblink. CI uses `tests/auth-fixture.sql` to supply the
minimal Auth schema and roles on PostgreSQL 17. In Sandbox, sign in to Blobo Account A and purchase Pro. On the same Apple ID,
sign out and switch to Blobo Account B. Verify that the app and widget deny Account B Pro even after
a restore. Switch back to A and confirm access returns. Also test restoring a previously unclaimed
purchase, a renewal followed by an older notification, a refund, and removal or leave from two devices. Check that a pending guest sees only the status, and that a guest can keep a cached local copy after
losing cloud access.

The free tier pauses a project after inactivity and has usage limits. The app refreshes on foreground and
when you pull to refresh.

## Auth and per-link progress upgrade

Deploy the updated `apple-link` and `delete-account` functions with the app. Apple sign-in requires a
fresh authorization code and successful server linking. The link function verifies Apple's ID token
against the caller's linked Apple subject. Legacy Apple users without a refresh token will be asked
to authorize again before deletion. Test with a valid session, an expired session, a different
provider account, and a missing Apple refresh token.

Applying `schema.sql` retires the old activity merge RPC and clears legacy shared coin and answer
totals once. Those totals could contain solo activity. The new RPC accepts shared-link totals
from the updated app. Ship the compatible app alongside the database change and include the app's
privacy manifest categories in the App Store Connect privacy questionnaire.

## Link lifecycle, activity and push upgrade

Apply the schema with the compatible iOS release. One open membership spans both roles. The
migration retains the earliest approved link, then the earliest request among conflicts, and
ends the remaining links. Ended rows preserve history, with guest identifiers removed from the
host's shared activity. An expired invite releases its slot immediately on access. Unapproved
requests expire after seven days, and frozen memberships end after 180 days. Schedule
`select public.end_expired_links();` periodically with an admin-owned Supabase Cron job to
persist expiry even when neither participant opens the app. The schema places pgcrypto in
`extensions`.

Shared activity uses installation-level cumulative counters. PostgreSQL bounds new coins at ten
per new answer in multiples of five. A link-wide member budget accrues at two answers per
15 minutes from approval with an initial eight-answer allowance. It applies across installation IDs and allows
offline batches. Existing totals are retained, and PostgreSQL supplies activity timestamps.
A detached copy remains selectable as **My saved blob** in Widget settings.

Cloud Pro requires both a verified StoreKit entitlement and server coverage for the matching
environment and original transaction ID. The app obtains coverage for the signed-in account and
shares it with the widget through the shared Keychain access group. Device-only builds and the
restricted tier can still use their tokenless StoreKit purchases.

Redeploy `nudge` and `delete-account` with their function-specific gateway settings from
`supabase/config.toml`. Devices register again after the upgrade with the APNs environment
from their signed build. A successful sign-out unregisters the installation on the server.
An offline sign-out stops local notification registration and may leave the previous server
registration until the device registers again or APNs invalidates the token.

Nudges and delivery targets commit in one transaction. APNs runs after commit. Set a random
`NUDGE_WORKER_SECRET` and schedule an HTTPS POST to `/functions/v1/nudge`, passing the
secret in `X-Nudge-Worker-Secret` from a protected scheduler secret. Send `Content-Type: application/json`
and the body `{}` to retry pending delivery
and purge expired abuse windows. A deployment without the worker should schedule
`select public.prune_abuse_windows();` with an admin-owned Supabase Cron job. The database derives
the window keys from verified Apple and Google subjects using a private HMAC key. Invite attempts
expire after ten minutes, nudges after four hours, and the host invite cooldown after seven days.
Those windows survive recreation with the same provider identity, even though account records cascade on deletion.
A retry can reuse the same APNs ID. Delivery can be repeated if Apple accepts a push and the
database acknowledgement fails. Pending nudges expire after four hours. Purge nudge history
after the cooldown window, and purge deletion receipts after the confirmation window you
provide to users (for example seven days). Deletion receipts allow the app to confirm a
completed delete even if the original response was lost. Auth deletion, guest activity scrub,
and database cascades commit together after Apple revocation is checkpointed. Deploy
`schema.sql` before the new Edge Functions so the deletion lease, Apple token storage RPC and
nudge request ID are available. The endpoints accept JSON POSTs from the native app and
server-to-server integrations. Browser-origin requests are rejected.
