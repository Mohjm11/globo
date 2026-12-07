-- Blob Co-Parenting backend: Supabase (Postgres). Paste into the SQL editor and run once.
-- Cross-platform (iOS now, Android later). Rules are enforced HERE, not just in the app.
-- Policies: nobody can write tables directly; all writes go through the RPCs below.

begin;

create extension if not exists pgcrypto;

-- Remove obsolete RPC signatures and their existing grants when upgrading.
drop function if exists public.create_invite(timestamptz, boolean, text, text, bigint, text);
drop function if exists public.refresh_host_entitlement(timestamptz, boolean, boolean);
drop function if exists public.mark_host_pro_revoked();
drop function if exists public.redeem_invite(text);

-- ---------------------------------------------------------------- tables

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  provider text not null default 'unknown',
  created_at timestamptz not null default now()
);

create table if not exists public.co_parent_links (
  id uuid primary key default gen_random_uuid(),
  blob_id uuid not null default gen_random_uuid(),
  host_id uuid not null references auth.users(id) on delete cascade,
  guest_id uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  invite_code text,
  invite_expires_at timestamptz,
  guest_requested_at timestamptz,
  guest_approved_at timestamptz,
  host_pro_valid_until timestamptz,
  host_pro_lifetime boolean not null default false,
  host_pro_refreshed_at timestamptz not null default now(),
  pro_revoked_at timestamptz,
  revoked_at timestamptz,
  guest_left_at timestamptz,
  host_deleted_at timestamptz
);
-- One open link (incl. pending invite) per host = the single "Friend Pass" slot.
create unique index if not exists one_open_link_per_host on public.co_parent_links(host_id)
  where revoked_at is null and guest_left_at is null and host_deleted_at is null;
create unique index if not exists active_invite_code on public.co_parent_links(invite_code)
  where invite_code is not null;
create index if not exists links_guest on public.co_parent_links(guest_id);

-- Prevent a concurrent write between reconciling legacy duplicates and adding the index.
lock table public.co_parent_links in share row exclusive mode;

-- Keep historical rows and blobs. If legacy duplicates exist, keep the earliest approved
-- membership (or earliest request) and end the rest, preserving each host's cooldown.
with ranked as (
  select id, row_number() over (
    partition by guest_id order by guest_approved_at nulls last, guest_requested_at nulls last, created_at, id
  ) as position
  from public.co_parent_links
  where guest_id is not null and revoked_at is null and guest_left_at is null and host_deleted_at is null
)
update public.co_parent_links l set guest_left_at = now()
from ranked where ranked.id = l.id and ranked.position > 1;

create unique index if not exists one_open_link_per_guest on public.co_parent_links(guest_id)
  where guest_id is not null and revoked_at is null and guest_left_at is null and host_deleted_at is null;

-- Use a separate Supabase project for each Apple environment. Include the environment in
-- the Apple keys because transaction identifiers are scoped to that environment.
create table if not exists public.apple_purchase_lineages (
  environment text not null,
  original_transaction_id text not null,
  user_id uuid references auth.users(id) on delete set null,
  -- Keep claimed lineages reserved even if the cloud account has been deleted.
  claimed boolean not null default false,
  primary key (environment, original_transaction_id)
);
create index if not exists apple_lineages_user on public.apple_purchase_lineages(user_id);

create table if not exists public.apple_transactions (
  environment text not null,
  transaction_id text not null,
  original_transaction_id text not null,
  product_id text not null,
  lifetime boolean not null,
  expires_at timestamptz,
  revoked_at timestamptz,
  upgraded boolean not null,
  signed_at timestamptz not null,
  primary key (environment, transaction_id),
  foreign key (environment, original_transaction_id)
    references public.apple_purchase_lineages(environment, original_transaction_id),
  check (lifetime = (expires_at is null))
);
create index if not exists apple_transactions_lineage
  on public.apple_transactions(environment, original_transaction_id);

create table if not exists public.apple_notifications (
  environment text not null,
  notification_uuid uuid not null,
  received_at timestamptz not null default now(),
  primary key (environment, notification_uuid)
);

create table if not exists public.host_entitlements (
  user_id uuid primary key references auth.users(id) on delete cascade,
  valid_until timestamptz,
  lifetime boolean not null,
  revoked_at timestamptz,
  refreshed_at timestamptz not null default now()
);

-- Legacy link snapshots were writable by clients. Invalidate unverified snapshots.
update public.co_parent_links l
   set host_pro_valid_until = null, host_pro_lifetime = false, pro_revoked_at = null
 where not exists (select 1 from public.host_entitlements e where e.user_id = l.host_id)
   and (l.host_pro_valid_until is not null or l.host_pro_lifetime or l.pro_revoked_at is not null);

create table if not exists public.shared_blobs (
  link_id uuid primary key references public.co_parent_links(id) on delete cascade,
  name text not null,
  outfit text not null default 'none',
  skin_hex bigint not null default 16311715,
  language text not null default 'french',
  appearance_updated_at timestamptz not null default now(),
  coins_by_user jsonb not null default '{}'::jsonb,
  answered_by_user jsonb not null default '{}'::jsonb,
  streak int not null default 0,
  last_active_day date,
  last_answered_at timestamptz,
  last_nudge_at timestamptz,
  last_nudge_by uuid,
  last_nudge_kind text
);

-- Retire the legacy endpoint and remove aggregates that may contain solo activity.
drop function if exists public.merge_shared_blob(uuid, jsonb);
alter table public.shared_blobs add column if not exists activity_version smallint not null default 1;
update public.shared_blobs set coins_by_user = '{}'::jsonb, answered_by_user = '{}'::jsonb, activity_version = 2
  where activity_version = 1;
alter table public.shared_blobs alter column activity_version set default 2;

create table if not exists public.redeem_attempts (
  id bigserial primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  at timestamptz not null default now()
);

create index if not exists redeem_attempts_user_at on public.redeem_attempts(user_id, at);

create table if not exists public.device_tokens (
  user_id uuid not null references auth.users(id) on delete cascade,
  token text not null,
  updated_at timestamptz not null default now(),
  primary key (user_id, token)
);

-- Service-role only (no policies): Sign in with Apple refresh tokens for revocation on deletion.
create table if not exists public.apple_tokens (
  user_id uuid primary key references auth.users(id) on delete cascade,
  refresh_token text not null,
  created_at timestamptz not null default now()
);

-- ---------------------------------------------------------------- RLS (read-only for participants)

alter table public.profiles enable row level security;
alter table public.co_parent_links enable row level security;
alter table public.shared_blobs enable row level security;
alter table public.redeem_attempts enable row level security;
alter table public.device_tokens enable row level security;
alter table public.apple_tokens enable row level security;
alter table public.apple_purchase_lineages enable row level security;
alter table public.apple_transactions enable row level security;
alter table public.apple_notifications enable row level security;
alter table public.host_entitlements enable row level security;

revoke all on public.apple_purchase_lineages, public.apple_transactions,
  public.apple_notifications, public.host_entitlements, public.redeem_attempts from public, anon, authenticated;
revoke insert, update, delete, truncate, references, trigger
  on public.co_parent_links, public.shared_blobs from public, anon, authenticated;

drop policy if exists "own profile" on public.profiles;
create policy "own profile" on public.profiles for select using (id = auth.uid());

drop policy if exists "participants read links" on public.co_parent_links;
create policy "participants read links" on public.co_parent_links
  for select to authenticated using (auth.uid() = host_id);

-- profile row on signup
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, provider)
  values (new.id, coalesce(new.raw_app_meta_data->>'provider', 'unknown'))
  on conflict do nothing;
  return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

-- ---------------------------------------------------------------- helpers

-- Mirrors CoParenting.status(of:) in the app.
create or replace function public.link_status(l public.co_parent_links) returns text
language sql stable as $$
  select case
    when l.host_deleted_at is not null or l.revoked_at is not null or l.guest_left_at is not null then 'ended'
    when l.guest_id is null then
      case when l.invite_expires_at is not null and l.invite_expires_at > now() then 'invite_pending'
           else 'invite_expired' end
    when l.guest_approved_at is null then 'awaiting_approval'
    when l.host_pro_lifetime or l.host_pro_valid_until > now() then 'active'
    when l.pro_revoked_at > coalesce(l.host_pro_valid_until, '-infinity') then 'frozen'
    when coalesce(l.host_pro_valid_until, '-infinity') + interval '7 days' >= now() then 'grace'
    else 'frozen'
  end
$$;

-- Guest reads require approval, an unended membership, and current Pro access.
-- Evaluate against the link even though guests have no direct SELECT policy on it.
create or replace function public.can_read_shared_blob(p_link uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.co_parent_links l where l.id = p_link
      and (l.host_id = auth.uid() or (l.guest_id = auth.uid() and public.link_status(l) = 'active'))
  )
$$;

drop policy if exists "participants read blob" on public.shared_blobs;
create policy "participants read blob" on public.shared_blobs
  for select to authenticated using (public.can_read_shared_blob(link_id));

-- Pending guests need the request ID to cancel. Approved guests also need a status
-- and, during grace, its end time. Return blob data only for active memberships.
create or replace function public.current_guest_link() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'id', l.id,
    'status', public.link_status(l),
    'valid_until', case when public.link_status(l) in ('active', 'grace') then l.host_pro_valid_until end,
    'lifetime', case when public.link_status(l) = 'active' then l.host_pro_lifetime end,
    'frozen_since', case when public.link_status(l) = 'frozen' then
      case when l.pro_revoked_at > coalesce(l.host_pro_valid_until, '-infinity') then l.pro_revoked_at
           else coalesce(l.host_pro_valid_until + interval '7 days', l.host_pro_refreshed_at) end
      end,
    'blob_id', case when b.link_id is not null then l.blob_id end,
    'shared_blobs', to_jsonb(b)
  )
  from public.co_parent_links l
  left join public.shared_blobs b on b.link_id = l.id and public.link_status(l) = 'active'
  where l.guest_id = auth.uid() and l.revoked_at is null and l.guest_left_at is null and l.host_deleted_at is null
$$;

-- Only called inside the service-role ingestion transaction, with the host lock held.
create or replace function public.refresh_host_entitlement(p_user uuid) returns void
language sql security definer set search_path = public as $$
  insert into public.host_entitlements (user_id, valid_until, lifetime, revoked_at)
  select p_user, max(t.expires_at) filter (where t.revoked_at is null and not t.upgraded),
    coalesce(bool_or(t.lifetime and t.revoked_at is null and not t.upgraded), false), max(t.revoked_at)
  from public.apple_transactions t
  join public.apple_purchase_lineages l using (environment, original_transaction_id)
  where l.user_id = p_user
  on conflict (user_id) do update
    set valid_until = excluded.valid_until, lifetime = excluded.lifetime,
        revoked_at = excluded.revoked_at, refreshed_at = now();

  update public.co_parent_links l
     set host_pro_valid_until = e.valid_until, host_pro_lifetime = e.lifetime,
         host_pro_refreshed_at = e.refreshed_at,
         pro_revoked_at = case when not e.lifetime and e.revoked_at > coalesce(e.valid_until, '-infinity') then e.revoked_at end
    from public.host_entitlements e
   where l.host_id = p_user and e.user_id = p_user
     and l.revoked_at is null and l.guest_left_at is null and l.host_deleted_at is null;
$$;

-- Accepts only normalized, verified Apple data from the Edge Functions. Receipt, lineage,
-- transaction updates, and entitlement recomputation commit together or all roll back.
create or replace function public.record_apple_purchase(
  p_environment text, p_notification uuid, p_original_transaction text, p_account_token uuid,
  p_claimant uuid, p_transactions jsonb)
returns text
language plpgsql security definer set search_path = public as $$
declare lineage public.apple_purchase_lineages; owner_id uuid;
begin
  if p_notification is not null then
    insert into public.apple_notifications (environment, notification_uuid)
    values (p_environment, p_notification) on conflict do nothing;
    if not found then return 'duplicate'; end if;
  end if;
  if p_original_transaction is null then return 'ignored'; end if;

  insert into public.apple_purchase_lineages (environment, original_transaction_id)
  values (p_environment, p_original_transaction) on conflict do nothing;
  select * into strict lineage from public.apple_purchase_lineages
   where environment = p_environment and original_transaction_id = p_original_transaction for update;

  if p_claimant is not null and (
    (p_account_token is not null and p_account_token <> p_claimant)
    or (lineage.claimed and lineage.user_id is distinct from p_claimant)
  ) then return 'purchase_already_linked'; end if;

  owner_id := lineage.user_id;
  if not lineage.claimed then
    -- A signed token always takes precedence over first association by possession.
    select id into owner_id from auth.users where id = coalesce(p_account_token, p_claimant) for key share;
    update public.apple_purchase_lineages
       set user_id = owner_id, claimed = owner_id is not null or p_account_token is not null
     where environment = p_environment and original_transaction_id = p_original_transaction;
  end if;

  if owner_id is not null then
    perform pg_advisory_xact_lock(hashtextextended('host-entitlement:' || owner_id::text, 0));
  end if;

  insert into public.apple_transactions as current_tx
    (environment, transaction_id, original_transaction_id, product_id, lifetime, expires_at, revoked_at, upgraded, signed_at)
  select p_environment, t.transaction_id, p_original_transaction, t.product_id,
         t.lifetime, t.expires_at, t.revoked_at, t.upgraded, t.signed_at
  from jsonb_to_recordset(p_transactions) as t(
    transaction_id text, product_id text, lifetime boolean, expires_at timestamptz,
    revoked_at timestamptz, upgraded boolean, signed_at timestamptz
  )
  on conflict (environment, transaction_id) do update
     set expires_at = excluded.expires_at,
         revoked_at = case when excluded.signed_at = current_tx.signed_at
                           then greatest(current_tx.revoked_at, excluded.revoked_at) else excluded.revoked_at end,
         upgraded = excluded.upgraded or (excluded.signed_at = current_tx.signed_at and current_tx.upgraded),
         signed_at = excluded.signed_at
   where current_tx.original_transaction_id = excluded.original_transaction_id
     and current_tx.product_id = excluded.product_id
     and (excluded.signed_at > current_tx.signed_at
       or (excluded.signed_at = current_tx.signed_at and (excluded.revoked_at is not null or excluded.upgraded)));

  if owner_id is not null then perform public.refresh_host_entitlement(owner_id); end if;
  return 'recorded';
end $$;

create or replace function public.jsonb_max_merge(a jsonb, b jsonb) returns jsonb
language sql immutable as $$
  select coalesce(jsonb_object_agg(k, greatest(coalesce((a->>k)::bigint, 0), coalesce((b->>k)::bigint, 0))), '{}'::jsonb)
  from (select jsonb_object_keys(coalesce(a,'{}'::jsonb)) as k union select jsonb_object_keys(coalesce(b,'{}'::jsonb))) keys
$$;

-- ---------------------------------------------------------------- RPCs

create or replace function public.create_invite(
  p_name text, p_outfit text, p_skin_hex bigint, p_language text)
returns public.co_parent_links
language plpgsql security definer set search_path = public, extensions as $$
declare uid uuid := auth.uid(); l public.co_parent_links; code text; last_end timestamptz;
        entitlement public.host_entitlements; violated_constraint text;
begin
  if uid is null then raise exception 'not_signed_in'; end if;
  perform pg_advisory_xact_lock(hashtextextended('host-entitlement:' || uid::text, 0));
  select * into entitlement from public.host_entitlements where user_id = uid;
  if not found or not (entitlement.lifetime or coalesce(entitlement.valid_until > clock_timestamp(), false)) then
    raise exception 'host_not_pro';
  end if;

  delete from public.co_parent_links
   where host_id = uid and guest_id is null and revoked_at is null and guest_left_at is null
     and (invite_expires_at is null or invite_expires_at <= now());

  if exists (select 1 from public.co_parent_links
              where host_id = uid and revoked_at is null and guest_left_at is null and host_deleted_at is null) then
    raise exception 'slot_in_use';
  end if;

  select max(greatest(coalesce(revoked_at, '-infinity'), coalesce(guest_left_at, '-infinity')))
    into last_end from public.co_parent_links where host_id = uid;
  if last_end is not null and last_end > now() - interval '7 days' then raise exception 'cooldown'; end if;

  loop
    code := lpad((((('x' || encode(gen_random_bytes(4), 'hex'))::bit(32))::bigint) % 1000000)::text, 6, '0');
    begin
      insert into public.co_parent_links
        (host_id, invite_code, invite_expires_at, host_pro_valid_until, host_pro_lifetime, pro_revoked_at)
      values (uid, code, now() + interval '30 minutes', entitlement.valid_until, entitlement.lifetime, null)
      returning * into l;
      exit;
    exception when unique_violation then
      get stacked diagnostics violated_constraint = constraint_name;
      if violated_constraint <> 'active_invite_code' then raise; end if;
    end;
  end loop;

  insert into public.shared_blobs (link_id, name, outfit, skin_hex, language)
  values (l.id, left(coalesce(nullif(p_name, ''), 'Mochi'), 16), p_outfit, p_skin_hex, p_language);
  return l;
end $$;

create or replace function public.redeem_invite(p_code text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); l public.co_parent_links; attempted_at timestamptz; violated_constraint text;
begin
  if uid is null then raise exception 'not_signed_in'; end if;
  perform pg_advisory_xact_lock(hashtextextended('redeem-invite:' || uid::text, 0));
  attempted_at := clock_timestamp();
  if (select count(*) from public.redeem_attempts where user_id = uid and at > attempted_at - interval '10 minutes') >= 5 then
    return jsonb_build_object('error', 'rate_limited');
  end if;
  insert into public.redeem_attempts (user_id, at) values (uid, attempted_at);

  -- Expected failures return normally so the attempt survives the RPC transaction.
  select * into l from public.co_parent_links where invite_code = p_code for update;
  if not found or l.revoked_at is not null or l.guest_left_at is not null or l.host_deleted_at is not null then
    return jsonb_build_object('error', 'invalid_code');
  end if;
  if l.guest_id is not null then return jsonb_build_object('error', 'already_claimed'); end if;
  if l.invite_expires_at is null or l.invite_expires_at <= clock_timestamp() then
    return jsonb_build_object('error', 'expired');
  end if;
  if l.host_id = uid then return jsonb_build_object('error', 'is_host'); end if;
  if not (l.host_pro_lifetime or coalesce(l.host_pro_valid_until > clock_timestamp(), false)) then
    return jsonb_build_object('error', 'host_pro_lapsed');
  end if;

  begin
    update public.co_parent_links
       set guest_id = uid, guest_requested_at = clock_timestamp(), invite_code = null, invite_expires_at = null
     where id = l.id;
  exception when unique_violation then
    get stacked diagnostics violated_constraint = constraint_name;
    if violated_constraint <> 'one_open_link_per_guest' then raise; end if;
    return jsonb_build_object('error', 'already_in_link');
  end;
  return jsonb_build_object('error', null);
end $$;

create or replace function public.approve_guest(p_link uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  update public.co_parent_links set guest_approved_at = now()
   where id = p_link and host_id = auth.uid() and guest_id is not null and guest_approved_at is null
     and revoked_at is null and guest_left_at is null and host_deleted_at is null;
  if not found then raise exception 'not_found'; end if;
end $$;

create or replace function public.decline_guest(p_link uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  update public.co_parent_links
     set guest_id = null, guest_requested_at = null, invite_code = null, invite_expires_at = null
   where id = p_link and host_id = auth.uid() and guest_approved_at is null;
  if not found then raise exception 'not_found'; end if;
end $$;

create or replace function public.remove_guest(p_link uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  update public.co_parent_links set revoked_at = now()
   where id = p_link and host_id = auth.uid() and revoked_at is null and guest_left_at is null;
  if not found then raise exception 'not_found'; end if;
end $$;

create or replace function public.leave_link(p_link uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  update public.co_parent_links set guest_left_at = now()
   where id = p_link and guest_id = auth.uid() and revoked_at is null and guest_left_at is null;
  if not found then raise exception 'not_found'; end if;
end $$;

-- Conflict-free merge: per-user counters only grow; users can only write THEIR OWN counter key.
create or replace function public.merge_link_activity(p_link uuid, p_payload jsonb)
returns public.shared_blobs
language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); l public.co_parent_links; b public.shared_blobs;
        p_day date := nullif(p_payload->>'last_active_day', '')::date;
        p_app timestamptz := coalesce(nullif(p_payload->>'appearance_updated_at', '')::timestamptz, '-infinity');
        p_ans timestamptz := nullif(p_payload->>'last_answered_at', '')::timestamptz;
begin
  select * into l from public.co_parent_links where id = p_link and uid in (host_id, guest_id) for update;
  if not found then raise exception 'not_found'; end if;
  if public.link_status(l) <> 'active' then raise exception 'not_active'; end if;
  select * into b from public.shared_blobs where link_id = p_link for update;

  b.coins_by_user := public.jsonb_max_merge(b.coins_by_user, jsonb_build_object(uid::text,
        coalesce((p_payload->'coins_by_user'->>uid::text)::bigint, 0)));
  b.answered_by_user := public.jsonb_max_merge(b.answered_by_user, jsonb_build_object(uid::text,
        coalesce((p_payload->'answered_by_user'->>uid::text)::bigint, 0)));
  if p_ans is not null and (b.last_answered_at is null or p_ans > b.last_answered_at) then
    b.last_answered_at := p_ans;
  end if;
  if p_day is not null and (b.last_active_day is null or p_day > b.last_active_day
      or (p_day = b.last_active_day and coalesce((p_payload->>'streak')::int, 0) > b.streak)) then
    b.last_active_day := p_day;
    b.streak := coalesce((p_payload->>'streak')::int, b.streak);
  end if;
  if p_app > b.appearance_updated_at then
    b.name := left(coalesce(nullif(p_payload->>'name', ''), b.name), 16);
    b.outfit := coalesce(p_payload->>'outfit', b.outfit);
    b.skin_hex := coalesce((p_payload->>'skin_hex')::bigint, b.skin_hex);
    b.language := coalesce(p_payload->>'language', b.language);
    b.appearance_updated_at := p_app;
  end if;

  update public.shared_blobs set name = b.name, outfit = b.outfit, skin_hex = b.skin_hex, language = b.language,
         appearance_updated_at = b.appearance_updated_at, coins_by_user = b.coins_by_user,
         answered_by_user = b.answered_by_user, streak = b.streak, last_active_day = b.last_active_day,
         last_answered_at = b.last_answered_at
   where link_id = p_link returning * into b;
  return b;
end $$;

-- Preset nudges only (no free text). Called by the `nudge` edge function, which then sends the push.
create or replace function public.send_nudge(p_link uuid, p_kind text) returns void
language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); l public.co_parent_links; b public.shared_blobs;
begin
  if p_kind not in ('missesYou', 'cheer', 'wakeUp', 'proud') then raise exception 'bad_kind'; end if;
  select * into l from public.co_parent_links where id = p_link and uid in (host_id, guest_id) for update;
  if not found then raise exception 'not_found'; end if;
  if public.link_status(l) <> 'active' then raise exception 'not_active'; end if;
  select * into b from public.shared_blobs where link_id = p_link for update;
  if b.last_nudge_by = uid and b.last_nudge_at is not null and b.last_nudge_at > now() - interval '4 hours' then
    raise exception 'nudge_cooldown';
  end if;
  update public.shared_blobs set last_nudge_at = now(), last_nudge_by = uid, last_nudge_kind = p_kind
   where link_id = p_link;
end $$;

create or replace function public.register_device_token(p_token text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'not_signed_in'; end if;
  insert into public.device_tokens (user_id, token) values (auth.uid(), p_token)
  on conflict (user_id, token) do update set updated_at = now();
end $$;

-- ---------------------------------------------------------------- grants

revoke execute on all functions in schema public from public, anon;
grant execute on function
  public.create_invite(text, text, bigint, text),
  public.redeem_invite(text), public.approve_guest(uuid), public.decline_guest(uuid),
  public.remove_guest(uuid), public.leave_link(uuid),
  public.can_read_shared_blob(uuid), public.current_guest_link(),
  public.merge_link_activity(uuid, jsonb), public.send_nudge(uuid, text), public.register_device_token(text)
  to authenticated;

revoke execute on function public.refresh_host_entitlement(uuid),
  public.record_apple_purchase(text, uuid, text, uuid, uuid, jsonb) from authenticated;
grant execute on function public.record_apple_purchase(text, uuid, text, uuid, uuid, jsonb) to service_role;

commit;
