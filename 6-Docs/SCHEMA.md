# Blobo: Data Schema

Local-first. Solo play never touches a server. Only Co-Parenting uses the cloud (CloudKit, $0).
"Status" below says what exists in code today vs. what is still planned.

## 1. Storage layers

| Layer | Where | Used for | Status |
|---|---|---|---|
| App-private | `UserDefaults` (App Group) key `appState.v1` | Onboarding, age tier, consent log, profile, account | Built (`AppState.swift`) |
| Widget-shared | `UserDefaults` (App Group) key `sharedState.v1` | Cards, coins, streak, feedback, schedule | Built (`SharedStore.swift`) |
| Pro entitlement | Verified StoreKit transactions in each process | App purchase gates and widget timelines/answers | Built (`StoreManager.swift`, `AnswerIntent.swift`) |
| Bundle | `Resources/vocab_*.json` | Vocabulary | Built |
| Supabase (Postgres + RLS) | Cloud | Co-Parenting link, shared blob, nudges | Built (`5-Backend-later/`, `CoParentingService.swift`), needs your project |

Decision: stay on Codable-in-UserDefaults for now (simple, widget-safe). Move to SwiftData only if
data outgrows it (hundreds of cards is fine). See TODO.txt.

## 2. Entities

### User / Account (`AuthAccount`)
| Field | Type | Notes |
|---|---|---|
| provider | `apple` \| `google` | |
| userID | String | Stable ID from the provider. No name or email stored |
| signedInAt | Date | |

### Access tier (`AccessTier`, inside `PersistedState`)
`full` or `restricted`. Derived from month/year of birth (youngest-possible assumption), then the
birth date is discarded. `restricted` = local-only: no sign-in, no CloudKit, no Co-Parenting.

### Pro Entitlement (runtime, `StoreManager`)
| Field | Source |
|---|---|
| isPro | A current StoreKit entitlement and, for cloud accounts, matching server-verified purchase coverage |
| activeProductID | annual / monthly / lifetime |
| expirationDate | nil for lifetime |
The app reconciles signed Apple transactions with the server's purchase ledger. The widget reads the
current account's verified coverage from the shared Keychain and independently checks StoreKit.

### Blob (`BlobProfile` + `SharedState`)
| Field | Type | Notes |
|---|---|---|
| language | `AppLanguage` | french, japanese (german, spanishMX planned) |
| outfit | `BlobOutfit` | procedural, see Outfits |
| skinHex | UInt32 | one of 5 pastel colors |
| name | String (≤16) | local; shared only in Co-Parenting |
| createdAt | Date | |
| coins, streak, lastActiveDay, lastAnsweredAt | Int / Date | game state |

### Outfits and Rooms (code-defined catalog, no assets)
- `BlobOutfit`: none, frenchBeret, hachimaki, tokyoHoodie. Planned: German, Mexican, VIP/holographic.
- Rooms: `RoomBackdrop` parameters (wall/floor colors, window sky from `TimeOfDay`).
  Planned `RoomTheme` enum: cozyDefault, parisianRooftop, tokyoRainyWindow, kyotoGarden, cottagecore (Pro).
- Unlocks (planned): `unlockedItemIDs: Set<String>` in `SharedState`, purchased with coins.

### Vocabulary (bundled JSON, `VocabEntry`)
`id, language, text, reading?, meaning, category, contexts[]` where contexts ∈ morning, midday, evening, night, any.

### Spaced repetition (`CardState`, keyed by vocab id in `SharedState.cards`)
`ease (≥1.3), intervalDays, repetitions, lapses, due, lastReviewed`. Widget answers are binary: quality 4 or 1.
Wrong answers come back after 1 hour; correct follow SM-2 intervals (1, 6, ×ease).

### Legal Consent Log (`ConsentRecord`, array in `PersistedState`)
`id, termsVersion, privacyVersion, acceptedAt, tier, appVersion, regionCode`.
Append-only. Re-consent is triggered when `LegalVersion` changes.

## 3. Co-Parenting (Supabase, cross-platform)

Co-Parenting uses Supabase for shared state and authorization. SQL enforces access and membership rules (`5-Backend-later/schema.sql`). The app reads through RLS and writes through RPCs.

### Design
- Tables: `co_parent_links`, `shared_blobs`, `redeem_attempts`, `device_tokens`, `apple_tokens` (service role only), `profiles`.
- Row-level security: participants can only **read** their own link and shared blob. Nobody can write tables directly.
- Invite codes: 6 digits, 30-minute expiry, single use, 5 guesses per 10 minutes per user, **host approval required**.
- One open membership across both roles, including pending requests and invites. 7-day cooldown after a guest leaves.
- No search, no profiles, no chat. Only 4 preset nudges, 1 per 4 hours (push via the `nudge` edge function + APNs).
- Both people must be signed in (Sign in with Apple or Google, exchanged for a Supabase session) and age-eligible.
- Shared-link counters merge by installation via `merge_link_activity`. PostgreSQL assigns activity times and appearance order. Solo activity is excluded.
- A second blob slot exists locally for Pro (`SharedState.second`), and the shared blob lives in `SharedState.together`.

### Tables (summary)
| Table | Key fields |
|---|---|
| `co_parent_links` | id, blob_id, host_id, guest_id, invite_code, invite_expires_at, guest_requested_at, guest_approved_at, host_pro_valid_until, host_pro_lifetime, pro_revoked_at, revoked_at, guest_left_at, host_deleted_at |
| `shared_blobs` | link_id, name, outfit, skin_hex, language, appearance_updated_at, coins_by_user, answered_by_user, streak, last_active_day, last_answered_at, last_nudge_* |
| `redeem_attempts` | user_id, at |
| `host_entitlements` | server-owned aggregate of verified coverage, lifetime status, and revocations |
| `apple_purchase_lineages`, `apple_transactions`, `apple_notifications` | server-only purchase association, verified transaction ledger, and deduplicated notification receipts |
| `device_tokens` | user_id, token |
| `apple_tokens` | user_id, refresh_token (for revocation on deletion) |

### Edge functions (`5-Backend-later/supabase/functions`)
`apple-link` (verify Apple identity and store refresh token), `delete-account` (revoke Apple access, delete hosted data and the cloud user, and end guest links),
`nudge` (record + push), `app-store-notifications` (verify Apple notifications and update host Pro),
and `reconcile-app-store` (authenticate the user and reconcile signed StoreKit purchases with Apple history).

### Status is computed, never stored
```
hostDeleted / hostRemoved / guestLeft            → ended
no guest: invite valid ? invitePending : inviteExpired
guest set, not approved                           → awaitingApproval
proRevokedAt (refund)                             → frozen immediately
lifetime, or now < hostProValidUntil              → active
now < validUntil + 7 days                         → graceReadOnly
else                                              → frozen (until 180 days, then ended)
```
Renewing Pro moves `hostProValidUntil` forward, so the link returns to `active` automatically.

### Revocation rules (summary)
| Event | Guest can | Shared blob |
|---|---|---|
| Host Pro active | play, nudge | live |
| Pro ended (grace, 7 days) | view local cache | cloud access paused for guest |
| Grace over | view local cache (frozen) | frozen, nothing decays |
| Host renews | play again | resumes |
| Refund / revocation with no remaining Pro coverage | view local cache | frozen immediately |
| Frozen 180 days | none | link may be ended and data deleted (local copy offered) |
| Host removes guest / guest leaves | none | link ends; host may re-invite after 7 days |
| Host deletes account | none | link ends; guest may keep a local solo copy |
The Host's own solo blob and progress are always free and always theirs.

### Cloud authorization
- The server derives host access from verified Apple transactions and checks it in the invite transaction.
  Active and approved guests can fetch shared blob state. Other unended guests see a minimal status response.
- Removed and departed guests lose both cloud reads and cloud status. The app offers a solo copy from its local cache.
- Postgres reserves one open membership across both roles and durably ends expired links. Failed guesses are recorded
  under a per-caller lock and remain in the rate-limit window.

## 4. Local erase and account deletion
| Data | Action | Status |
|---|---|---|
| `appState.v1`, `sharedState.v1` | delete | Built |
| Google session | sign out | Built |
| Cloud link + shared blob + device tokens + auth user | `delete-account` edge function | Built (needs deploy) |
| Sign in with Apple token | revoked by `delete-account` | Built (needs deploy + Apple key) |
| Subscription | user manages in Apple ID settings. Claimed purchase IDs remain reserved after deleting the cloud account | Disclosed in UI |
