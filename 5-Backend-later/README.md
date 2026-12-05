# Blob backend (Supabase free tier)

Cross-platform Co-Parenting: iOS now, Android later. All rules (one guest slot, 30-minute single-use
codes, 5 guesses per 10 minutes, host approval, 7-day grace, freeze, 7-day cooldown, nudge cooldown) are
enforced in SQL (`schema.sql`). The app only calls RPCs; tables are read-only to participants via RLS.

## Setup (about 30 minutes)
1. Create a project at supabase.com (free).
2. SQL editor: paste and run `schema.sql`.
3. Authentication > Providers:
   - Apple: enable; "Client IDs" = your app's bundle ID.
   - Google: enable; Client ID = your iOS OAuth client ID; turn on "Skip nonce checks" (needed for the
     Google iOS SDK flow used in the app).
4. Install the Supabase CLI, then from this folder: `supabase link` and `supabase functions deploy apple-link delete-account nudge app-store-notifications`.
5. Secrets (`supabase secrets set KEY=value`):
   - `APPLE_CLIENT_ID` (bundle ID), `APPLE_TEAM_ID`, `APPLE_KEY_ID`, `APPLE_PRIVATE_KEY`
     (a Sign in with Apple key `.p8`, newlines as `\n`)
   - `APNS_KEY_ID`, `APNS_PRIVATE_KEY` (an APNs `.p8` key; can be the same key if enabled for both),
     `APNS_SANDBOX=true` while testing
6. App Store Connect > App > App Information > App Store Server Notifications (V2): set the URL of
   `app-store-notifications` for both Production and Sandbox.
7. In the app: put the project URL and the anon key into `BackendConfig.swift`.
8. Xcode: add the Push Notifications capability.

## Things to know
- Free tier pauses a project after a week of inactivity and has usage limits. Fine for launch; watch it.
- `app-store-notifications` verifies signatures but should also validate the full certificate chain
  before production (see the comment in the file).
- Purchases are mapped to users with `appAccountToken` (the app sets it when signed in). A purchase made
  before signing in is picked up the next time the host's app publishes its entitlement.
- Nobody can read another user's data: all policies are participant-only, and `apple_tokens` has no
  policies at all (service role only).
- Free-tier Realtime isn't used; the app refreshes on foreground and when you pull to refresh.
