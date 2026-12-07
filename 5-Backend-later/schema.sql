-- Blob Co-Parenting backend: Supabase (Postgres). Paste into the SQL editor and run once.
-- Cross-platform (iOS now, Android later). Rules are enforced HERE, not just in the app.
-- Policies: nobody can write tables directly; all writes go through the RPCs below.

begin;

create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;
-- Fresh and legacy deployments may have installed pgcrypto into public.
do $$
begin
  if exists (select 1 from pg_extension where extname = 'pgcrypto'
             and extnamespace <> 'extensions'::regnamespace) then
    alter extension pgcrypto set schema extensions;
  end if;
end $$;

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

alter table public.co_parent_links add column if not exists expired_at timestamptz;
drop index if exists public.one_open_link_per_host;
create unique index one_open_link_per_host on public.co_parent_links(host_id)
  where revoked_at is null and guest_left_at is null and host_deleted_at is null and expired_at is null;
drop index if exists public.one_open_link_per_guest;

-- Prevent a concurrent write between reconciling legacy duplicates and adding the index.
lock table public.co_parent_links in share row exclusive mode;

-- Keep historical rows and blobs. If legacy duplicates exist, keep the earliest approved
-- membership (or earliest request) and end the rest, preserving each host's cooldown.
with ranked as (
  select id, row_number() over (
    partition by guest_id order by guest_approved_at nulls last, guest_requested_at nulls last, created_at, id
  ) as position
  from public.co_parent_links
  where guest_id is not null and revoked_at is null and guest_left_at is null and host_deleted_at is null and expired_at is null
)
update public.co_parent_links l set guest_left_at = now()
from ranked where ranked.id = l.id and ranked.position > 1;

create unique index if not exists one_open_link_per_guest on public.co_parent_links(guest_id)
  where guest_id is not null and revoked_at is null and guest_left_at is null and host_deleted_at is null and expired_at is null;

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

-- Abuse windows have a fixed expiry and no reference back to the deleted account.
create table if not exists public.abuse_bucket_secret (
  singleton boolean primary key default true check (singleton),
  secret bytea not null
);
insert into public.abuse_bucket_secret (secret) values (extensions.gen_random_bytes(32))
  on conflict do nothing;

create table if not exists public.abuse_windows (
  kind text not null check (kind in ('redeem', 'nudge', 'host_invite')),
  bucket bytea not null,
  expires_at timestamptz not null,
  primary key (kind, bucket, expires_at)
);
create index if not exists abuse_windows_expiry on public.abuse_windows(expires_at);
alter table public.abuse_bucket_secret enable row level security;
alter table public.abuse_windows enable row level security;
revoke all on public.abuse_bucket_secret, public.abuse_windows from public, anon, authenticated, service_role;

create table if not exists public.device_tokens (
  user_id uuid not null references auth.users(id) on delete cascade,
  token text not null,
  updated_at timestamptz not null default now(),
  primary key (user_id, token)
);

alter table public.device_tokens add column if not exists environment text check (environment in ('development', 'production'));
alter table public.device_tokens add column if not exists installation_id uuid;
alter table public.device_tokens add column if not exists session_id uuid;
-- Legacy registrations lack both identity and environment. Devices register again after upgrade.
delete from public.device_tokens where environment is null or installation_id is null or session_id is null;
alter table public.device_tokens alter column environment set not null;
alter table public.device_tokens alter column installation_id set not null;
alter table public.device_tokens alter column session_id set not null;
alter table public.device_tokens drop constraint if exists device_tokens_pkey;
alter table public.device_tokens add constraint device_tokens_pkey primary key (environment, token);
create index if not exists device_tokens_user_installation on public.device_tokens(user_id, installation_id);

create table if not exists public.push_signed_out_sessions (
  session_id uuid primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  signed_out_at timestamptz not null default now()
);

create table if not exists public.nudges (
  id uuid primary key default gen_random_uuid(),
  link_id uuid not null references public.co_parent_links(id) on delete cascade,
  sender_id uuid not null references auth.users(id) on delete cascade,
  recipient_id uuid not null references auth.users(id) on delete cascade,
  kind text not null,
  created_at timestamptz not null default now()
);
alter table public.nudges add column if not exists request_id uuid;
create unique index if not exists nudges_sender_request on public.nudges(sender_id, request_id)
  where request_id is not null;
create index if not exists nudges_sender_cooldown on public.nudges(link_id, sender_id, created_at desc);
create index if not exists nudges_account_cooldown on public.nudges(sender_id, created_at desc);

create table if not exists public.nudge_deliveries (
  id uuid primary key default gen_random_uuid(),
  nudge_id uuid not null references public.nudges(id) on delete cascade,
  environment text not null,
  token text not null,
  installation_id uuid not null,
  lease_until timestamptz,
  finished_at timestamptz
);
create index if not exists nudge_deliveries_event on public.nudge_deliveries(nudge_id);
alter table public.nudges enable row level security;
alter table public.nudge_deliveries enable row level security;
alter table public.push_signed_out_sessions enable row level security;
revoke all on public.nudges, public.nudge_deliveries, public.push_signed_out_sessions from public, anon, authenticated;

-- Service-role only (no policies): Sign in with Apple refresh tokens for revocation on deletion.
create table if not exists public.apple_tokens (
  user_id uuid primary key references auth.users(id) on delete cascade,
  refresh_token text not null,
  created_at timestamptz not null default now()
);

-- One reservation across both roles, including pending invites and requests.
create table if not exists public.link_memberships (
  user_id uuid primary key references auth.users(id) on delete cascade,
  link_id uuid not null references public.co_parent_links(id) on delete cascade
);
create index if not exists link_memberships_link on public.link_memberships(link_id);

create table if not exists public.link_device_activity (
  link_id uuid references public.co_parent_links(id) on delete cascade,
  user_id uuid references auth.users(id) on delete cascade,
  device_id uuid,
  coins bigint not null check (coins >= 0),
  answers bigint not null check (answers >= 0),
  primary key (link_id, user_id, device_id)
);

alter table public.apple_tokens add column if not exists revoked_at timestamptz;
alter table public.link_memberships enable row level security;
alter table public.link_device_activity enable row level security;
revoke all on public.link_memberships, public.link_device_activity from public, anon, authenticated;

-- One short lease per account around Apple's external revocation call.
create table if not exists public.account_deletion_leases (
  user_id uuid primary key references auth.users(id) on delete cascade,
  lease_id uuid not null,
  expires_at timestamptz not null
);
alter table public.account_deletion_leases enable row level security;
revoke all on public.account_deletion_leases from public, anon, authenticated;

-- Short-lived confirmation survives auth.users deletion and a lost HTTP response.
create table if not exists public.account_deletion_receipts (
  id uuid primary key,
  target_id uuid not null,
  created_at timestamptz not null default now(),
  completed_at timestamptz
);
create index if not exists account_deletion_receipts_target on public.account_deletion_receipts(target_id);
alter table public.account_deletion_receipts enable row level security;
revoke all on public.account_deletion_receipts from public, anon, authenticated;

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

revoke all on public.apple_tokens from public, anon, authenticated;
grant select, update on public.apple_tokens to service_role;
grant select on public.account_deletion_receipts, public.nudge_deliveries to service_role;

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

create or replace function public.link_frozen_since(l public.co_parent_links) returns timestamptz
language sql immutable as $$
  select case when l.pro_revoked_at > coalesce(l.host_pro_valid_until, '-infinity') then l.pro_revoked_at
              else coalesce(l.host_pro_valid_until + interval '168 hours', l.guest_approved_at, l.created_at) end
$$;

create or replace function public.link_status(l public.co_parent_links) returns text
language sql stable as $$
  select case
    when coalesce(l.host_deleted_at, l.revoked_at, l.guest_left_at, l.expired_at) is not null then 'ended'
    when l.guest_approved_at is null and
      coalesce(l.guest_requested_at + interval '168 hours', l.invite_expires_at, l.created_at) <= now() then 'invite_expired'
    when l.guest_id is null then 'invite_pending'
    when l.guest_approved_at is null then 'awaiting_approval'
    when l.host_pro_lifetime or l.host_pro_valid_until > now() then 'active'
    when public.link_frozen_since(l) + interval '4320 hours' <= now() then 'ended'
    when l.pro_revoked_at > coalesce(l.host_pro_valid_until, '-infinity') then 'frozen'
    when l.host_pro_valid_until + interval '168 hours' > now() then 'grace'
    else 'frozen'
  end
$$;

create or replace function public.link_next_transition(l public.co_parent_links) returns timestamptz
language sql stable as $$
  select case public.link_status(l)
    when 'invite_pending' then l.invite_expires_at
    when 'awaiting_approval' then l.guest_requested_at + interval '168 hours'
    when 'active' then case when not l.host_pro_lifetime then l.host_pro_valid_until end
    when 'grace' then public.link_frozen_since(l)
    when 'frozen' then public.link_frozen_since(l) + interval '4320 hours'
  end
$$;

-- Release reservations and scrub guest-owned fields in the same transaction as a link ends.
create or replace function public.sync_link_membership() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'UPDATE' then
    if (old.guest_id is distinct from new.guest_id or
        coalesce(new.revoked_at, new.guest_left_at, new.host_deleted_at, new.expired_at) is not null)
       and old.guest_id is not null then
      update public.shared_blobs set
        coins_by_user = coins_by_user - old.guest_id::text,
        answered_by_user = answered_by_user - old.guest_id::text,
        last_nudge_at = case when last_nudge_by = old.guest_id then null else last_nudge_at end,
        last_nudge_kind = case when last_nudge_by = old.guest_id then null else last_nudge_kind end,
        last_nudge_by = nullif(last_nudge_by, old.guest_id)
      where link_id = new.id;
      delete from public.link_device_activity where link_id = new.id and user_id = old.guest_id;
      delete from public.nudges where link_id = new.id;
    end if;

    delete from public.link_memberships where link_id = new.id
      and (coalesce(new.revoked_at, new.guest_left_at, new.host_deleted_at, new.expired_at) is not null
        or user_id not in (new.host_id, coalesce(new.guest_id, new.host_id)));
  end if;

  if coalesce(new.revoked_at, new.guest_left_at, new.host_deleted_at, new.expired_at) is null then
    insert into public.link_memberships (user_id, link_id)
    select member, new.id from unnest(array[new.host_id, new.guest_id]) as member
      where member is not null and not exists (
        select 1 from public.link_memberships m where m.user_id = member and m.link_id = new.id
      ) order by member;
  end if;
  return new;
end $$;

create or replace function public.end_expired_links(p_user uuid default null) returns void
language sql security definer set search_path = public as $$
  update public.co_parent_links l set expired_at = now(), invite_code = null
  where coalesce(l.revoked_at, l.guest_left_at, l.host_deleted_at, l.expired_at) is null
    and (p_user is null or p_user in (l.host_id, l.guest_id))
    and public.link_status(l) in ('invite_expired', 'ended')
$$;

-- Bootstrap reservations on upgrade. Prefer established links, then oldest requests.
select public.end_expired_links();
do $$
declare l public.co_parent_links;
begin
  for l in select * from public.co_parent_links
    where coalesce(revoked_at, guest_left_at, host_deleted_at, expired_at) is null
    order by guest_approved_at nulls last, guest_requested_at nulls last, created_at, id
  loop
    begin
      insert into public.link_memberships(user_id, link_id)
      select member, l.id from unnest(array[l.host_id, l.guest_id]) as member
        where member is not null and not exists (
          select 1 from public.link_memberships m where m.user_id = member and m.link_id = l.id
        ) order by member;
    exception when unique_violation then
      update public.co_parent_links set expired_at = now(), invite_code = null where id = l.id;
    end;
  end loop;
end $$;

drop trigger if exists sync_link_membership on public.co_parent_links;
create trigger sync_link_membership after insert or update of guest_id, revoked_at, guest_left_at, host_deleted_at, expired_at
  on public.co_parent_links for each row execute function public.sync_link_membership();

-- Scrub any historical guest keys left by earlier versions.
update public.shared_blobs b set
  coins_by_user = b.coins_by_user - l.guest_id::text,
  answered_by_user = b.answered_by_user - l.guest_id::text,
  last_nudge_at = case when b.last_nudge_by = l.guest_id then null else b.last_nudge_at end,
  last_nudge_kind = case when b.last_nudge_by = l.guest_id then null else b.last_nudge_kind end,
  last_nudge_by = nullif(b.last_nudge_by, l.guest_id)
from public.co_parent_links l
where l.id = b.link_id and l.guest_id is not null
  and coalesce(l.revoked_at, l.guest_left_at, l.host_deleted_at, l.expired_at) is not null;

create or replace function public.prepare_account_deletion(p_receipt uuid, p_target uuid) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  perform 1 from auth.users where id = p_target for key share;
  if not found then
    return exists (select 1 from public.account_deletion_receipts
      where id = p_receipt and target_id = p_target and completed_at is not null);
  end if;
  insert into public.account_deletion_receipts (id, target_id) values (p_receipt, p_target)
    on conflict (id) do nothing;
  return exists (select 1 from public.account_deletion_receipts where id = p_receipt and target_id = p_target);
end $$;

create or replace function public.claim_account_deletion(p_target uuid, p_lease uuid) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  perform 1 from auth.users where id = p_target for update;
  if not found then return false; end if;
  insert into public.account_deletion_leases as current_lease (user_id, lease_id, expires_at)
    values (p_target, p_lease, clock_timestamp() + interval '60 seconds')
    on conflict (user_id) do update set lease_id = excluded.lease_id, expires_at = excluded.expires_at
      where current_lease.expires_at <= clock_timestamp();
  return found;
end $$;

create or replace function public.release_account_deletion(p_target uuid, p_lease uuid) returns void
language sql security definer set search_path = '' as $$
  delete from public.account_deletion_leases where user_id = p_target and lease_id = p_lease;
$$;

create or replace function public.store_apple_refresh_token(p_user uuid, p_token text) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  perform 1 from auth.users where id = p_user for update;
  if not found or exists (select 1 from public.account_deletion_leases
    where user_id = p_user and expires_at > clock_timestamp()) then return false; end if;
  insert into public.apple_tokens (user_id, refresh_token)
    values (p_user, p_token)
    on conflict (user_id) do update set refresh_token = excluded.refresh_token, revoked_at = null;
  return true;
end $$;

-- Auth identities are provider-verified. User metadata and client installation IDs
-- cannot select a fresh bucket. The account fallback supports users without OAuth.
create or replace function public.abuse_buckets(p_user uuid) returns bytea[]
language sql stable security definer set search_path = '' as $$
  with identities as (
    select i.provider, i.provider_id from auth.identities i
     where i.user_id = p_user and i.provider in ('apple', 'google') and i.provider_id <> ''
  ), subjects as (
    select provider, provider_id from identities
    union all select 'account', p_user::text where not exists (select 1 from identities)
  )
  select array_agg(bucket order by bucket) from (
    select distinct extensions.hmac(
      convert_to(jsonb_build_array(s.provider, s.provider_id)::text, 'UTF8'), k.secret, 'sha256') as bucket
    from subjects s cross join public.abuse_bucket_secret k
  ) hashed;
$$;

create or replace function public.lock_abuse_buckets(p_user uuid, p_kind text) returns bytea[]
language plpgsql security definer set search_path = '' as $$
declare buckets bytea[]; bucket bytea;
begin
  -- Hold the account through the write so deletion cannot race its cascade.
  perform 1 from auth.users where id = p_user for key share;
  if not found then raise exception 'not_signed_in'; end if;
  buckets := public.abuse_buckets(p_user);
  foreach bucket in array buckets loop
    perform pg_advisory_xact_lock(hashtextextended(p_kind || ':' || encode(bucket, 'hex'), 0));
  end loop;
  return buckets;
end $$;

create or replace function public.prune_abuse_windows() returns void
language sql security definer set search_path = '' as $$
  delete from public.abuse_windows where expires_at <= statement_timestamp();
  delete from public.redeem_attempts where at <= statement_timestamp() - interval '10 minutes';
$$;

-- Upgrade recent attempts and sends while their account identities are still available.
lock table public.redeem_attempts, public.nudges in share row exclusive mode;
insert into public.abuse_windows (kind, bucket, expires_at)
select 'redeem', bucket, a.at + interval '10 minutes'
  from public.redeem_attempts a cross join lateral unnest(public.abuse_buckets(a.user_id)) as b(bucket)
 where a.at > statement_timestamp() - interval '10 minutes'
union all
select 'nudge', bucket, n.created_at + interval '4 hours'
  from public.nudges n cross join lateral unnest(public.abuse_buckets(n.sender_id)) as b(bucket)
 where n.created_at > statement_timestamp() - interval '4 hours'
on conflict do nothing;

-- Auth deletion and public-data cleanup commit together through FK cascades.
create or replace function public.end_guest_links_on_delete() returns trigger
language plpgsql security definer set search_path = public as $$
declare buckets bytea[] := public.abuse_buckets(old.id); ended_at timestamptz := clock_timestamp();
begin
  perform 1 from public.apple_tokens where user_id = old.id and revoked_at is null for update;
  if found then raise exception 'apple_revocation_pending'; end if;

  -- Preserve the remaining window. Deleting an active approved host link starts the
  -- same seven-day cooldown as ending it normally.
  insert into public.abuse_windows (kind, bucket, expires_at)
  select 'host_invite', bucket, latest.closed_at + interval '168 hours'
    from unnest(buckets) as b(bucket)
    cross join (
      select max(greatest(l.revoked_at, l.guest_left_at,
        case when coalesce(l.expired_at, l.revoked_at, l.guest_left_at, l.host_deleted_at) is null
          then ended_at end)) as closed_at
      from public.co_parent_links l
      where l.host_id = old.id and l.guest_approved_at is not null
    ) latest
   where latest.closed_at > ended_at - interval '168 hours'
  on conflict do nothing;

  update public.co_parent_links set guest_left_at = coalesce(guest_left_at, now()), guest_id = null
    where guest_id = old.id;
  update public.account_deletion_receipts set completed_at = now()
    where target_id = old.id and completed_at is null;
  return old;
end $$;
drop trigger if exists end_guest_links_on_delete on auth.users;
create trigger end_guest_links_on_delete before delete on auth.users
  for each row execute function public.end_guest_links_on_delete();

create or replace function public.current_host_link() returns jsonb
language plpgsql security definer set search_path = public as $$
declare result jsonb;
begin
  if auth.uid() is null then return null; end if;
  perform public.end_expired_links(auth.uid());
  select to_jsonb(l) || jsonb_build_object('shared_blobs', to_jsonb(b),
      'server_status', public.link_status(l), 'next_transition_at', public.link_next_transition(l),
      'frozen_since', case when public.link_status(l) = 'frozen' then public.link_frozen_since(l) end)
    into result from public.co_parent_links l join public.shared_blobs b on b.link_id = l.id
    where l.host_id = auth.uid() and public.link_status(l) not in ('ended', 'invite_expired')
    order by l.created_at desc limit 1;
  return result;
end $$;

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
    'next_transition_at', public.link_next_transition(l),
    'valid_until', case when public.link_status(l) in ('active', 'grace') then l.host_pro_valid_until end,
    'lifetime', case when public.link_status(l) = 'active' then l.host_pro_lifetime end,
    'frozen_since', case when public.link_status(l) = 'frozen' then public.link_frozen_since(l) end,
    'blob_id', case when b.link_id is not null then l.blob_id end,
    'shared_blobs', to_jsonb(b)
  )
  from public.co_parent_links l
  left join public.shared_blobs b on b.link_id = l.id and public.link_status(l) = 'active'
  where l.guest_id = auth.uid() and public.link_status(l) not in ('ended', 'invite_expired')
  limit 1
$$;

-- Only called inside the service-role ingestion transaction, with the host lock held.
create or replace function public.refresh_host_entitlement(p_user uuid) returns void
language sql security definer set search_path = public as $$
  select public.end_expired_links(p_user);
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
     and coalesce(l.revoked_at, l.guest_left_at, l.host_deleted_at, l.expired_at) is null;
$$;

create or replace function public.current_purchase_coverage()
returns table (environment text, original_transaction_id text, valid_until timestamptz)
language sql stable security definer set search_path = '' as $$
  select l.environment, l.original_transaction_id,
    case when bool_or(t.lifetime) then null else max(t.expires_at) end
  from public.apple_purchase_lineages l
  join public.apple_transactions t using (environment, original_transaction_id)
  where l.user_id = auth.uid() and l.claimed
    and t.revoked_at is null and not t.upgraded
    and (t.lifetime or t.expires_at > statement_timestamp())
  group by l.environment, l.original_transaction_id;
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
        entitlement public.host_entitlements; violated_constraint text; buckets bytea[];
begin
  if uid is null then raise exception 'not_signed_in'; end if;
  buckets := public.lock_abuse_buckets(uid, 'host_invite');
  perform pg_advisory_xact_lock(hashtextextended('host-entitlement:' || uid::text, 0));
  select * into entitlement from public.host_entitlements where user_id = uid;
  if not found or not (entitlement.lifetime or coalesce(entitlement.valid_until > clock_timestamp(), false)) then
    raise exception 'host_not_pro';
  end if;

  if p_outfit is null or p_outfit not in ('none', 'frenchBeret', 'hachimaki', 'tokyoHoodie',
                      'lederhosen', 'sombrero', 'luchadorMask', 'starCrown') then
    raise exception 'bad_outfit';
  end if;

  perform public.end_expired_links(uid);
  if exists (select 1 from public.link_memberships where user_id = uid) then
    raise exception 'slot_in_use';
  end if;

  select max(greatest(coalesce(revoked_at, '-infinity'), coalesce(guest_left_at, '-infinity')))
    into last_end from public.co_parent_links where host_id = uid and guest_approved_at is not null;
  if last_end > now() - interval '168 hours' or exists (
    select 1 from public.abuse_windows where kind = 'host_invite'
      and bucket = any(buckets) and expires_at > clock_timestamp()
  ) then raise exception 'cooldown'; end if;

  loop
    code := lpad((((('x' || encode(extensions.gen_random_bytes(4), 'hex'))::bit(32))::bigint) % 1000000)::text, 6, '0');
    begin
      insert into public.co_parent_links
        (host_id, invite_code, invite_expires_at, host_pro_valid_until, host_pro_lifetime, pro_revoked_at)
      values (uid, code, now() + interval '30 minutes', entitlement.valid_until, entitlement.lifetime, null)
      returning * into l;
      exit;
    exception when unique_violation then
      get stacked diagnostics violated_constraint = constraint_name;
      if violated_constraint = 'link_memberships_pkey' then raise exception 'slot_in_use'; end if;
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
declare uid uuid := auth.uid(); l public.co_parent_links; attempted_at timestamptz;
  violated_constraint text; buckets bytea[];
begin
  if uid is null then raise exception 'not_signed_in'; end if;
  buckets := public.lock_abuse_buckets(uid, 'redeem');
  perform public.end_expired_links(uid);
  attempted_at := clock_timestamp();
  if exists (select 1 from public.abuse_windows where kind = 'redeem'
    and bucket = any(buckets) and expires_at > attempted_at group by bucket having count(*) >= 5) then
    return jsonb_build_object('error', 'rate_limited');
  end if;
  insert into public.abuse_windows (kind, bucket, expires_at)
    select 'redeem', bucket, attempted_at + interval '10 minutes' from unnest(buckets) as b(bucket)
    on conflict do nothing;

  -- Expected failures return normally so the attempt survives the RPC transaction.
  if p_code is null or p_code !~ '^[0-9]{6}$' then
    return jsonb_build_object('error', 'invalid_code');
  end if;
  select * into l from public.co_parent_links where invite_code = p_code for update;
  if not found or coalesce(l.revoked_at, l.guest_left_at, l.host_deleted_at, l.expired_at) is not null then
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
    if violated_constraint not in ('one_open_link_per_guest', 'link_memberships_pkey') then raise; end if;
    return jsonb_build_object('error', 'already_in_link');
  end;
  return jsonb_build_object('error', null);
end $$;

create or replace function public.approve_guest(p_link uuid) returns void
language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); l public.co_parent_links;
begin
  if uid is null then raise exception 'not_signed_in'; end if;
  -- Match purchase updates' lock order. Check eligibility after taking the row lock.
  perform pg_advisory_xact_lock(hashtextextended('host-entitlement:' || uid::text, 0));
  select * into l from public.co_parent_links where id = p_link and host_id = uid for update;
  if not found or l.guest_id is null then raise exception 'not_found'; end if;
  if l.guest_approved_at is not null and public.link_status(l) in ('active', 'grace', 'frozen') then
    return;
  end if;
  if public.link_status(l) <> 'awaiting_approval'
    or l.guest_requested_at + interval '168 hours' <= clock_timestamp()
    or not exists (select 1 from public.host_entitlements e where e.user_id = uid
                   and (e.lifetime or e.valid_until > clock_timestamp())) then
    raise exception 'not_found';
  end if;
  update public.co_parent_links set guest_approved_at = clock_timestamp() where id = l.id;
end $$;

create or replace function public.decline_guest(p_link uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  update public.co_parent_links
     set expired_at = now(), invite_code = null
   where id = p_link and host_id = auth.uid() and guest_approved_at is null and public.link_status(co_parent_links) in ('invite_pending', 'awaiting_approval');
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

-- Each installation publishes its own monotonic totals. A retry is a no-op and
-- two devices contribute independently. Link rows serialize writes and server timestamps.
drop function if exists public.merge_link_activity(uuid, jsonb);
create or replace function public.merge_link_activity(p_link uuid, p_device uuid, p_payload jsonb)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); l public.co_parent_links; b public.shared_blobs;
  old_coins bigint; old_answers bigint; next_coins bigint; next_answers bigint;
  coin_delta bigint; answer_delta bigint; member_answers bigint; answer_limit bigint;
  event_time timestamptz; event_day date;
begin
  -- Deletion takes the auth row before removing links and installation activity.
  perform 1 from auth.users where id = uid for key share;
  if not found then raise exception 'not_signed_in'; end if;
  select * into l from public.co_parent_links where id = p_link and uid in (host_id, guest_id) for update;
  if not found then raise exception 'not_found'; end if;
  if public.link_status(l) <> 'active' then raise exception 'not_active'; end if;
  select * into strict b from public.shared_blobs where link_id = p_link for update;
  event_time := clock_timestamp();
  event_day := (event_time at time zone 'UTC')::date;
  select coins, answers into old_coins, old_answers from public.link_device_activity
    where link_id = p_link and user_id = uid and device_id = p_device;
  old_coins := coalesce(old_coins, 0);
  old_answers := coalesce(old_answers, 0);
  next_coins := old_coins;
  next_answers := old_answers;
  if p_device is null or jsonb_typeof(p_payload) is distinct from 'object' then
    raise exception 'invalid_activity';
  end if;
  if p_payload ?| array['coins', 'answers'] then
    if jsonb_typeof(p_payload->'coins') is distinct from 'number'
      or jsonb_typeof(p_payload->'answers') is distinct from 'number'
      or (p_payload->>'coins') !~ '^[0-9]{1,10}$' or (p_payload->>'answers') !~ '^[0-9]{1,10}$' then
      raise exception 'invalid_activity';
    end if;
    next_coins := greatest(old_coins, (p_payload->>'coins')::bigint);
    next_answers := greatest(old_answers, (p_payload->>'answers')::bigint);
    coin_delta := next_coins - old_coins;
    answer_delta := next_answers - old_answers;
    member_answers := coalesce((b.answered_by_user->>uid::text)::bigint, 0);

    -- Budget two devices' worth of quarter-hour slots per member, plus eight
    -- answers for schedule changes. Elapsed server time allows offline batches
    -- and the aggregate bound applies across all installation IDs.
    answer_limit := 8 + 2 * floor(extract(epoch from (event_time - l.guest_approved_at)) / 900)::bigint;
    if coin_delta > 10 * answer_delta or coin_delta % 5 <> 0
      or (answer_delta > 0 and answer_delta > answer_limit - member_answers) then
      raise exception 'invalid_activity';
    end if;
    if answer_delta > 0 then
      insert into public.link_device_activity (link_id, user_id, device_id, coins, answers)
        values (p_link, uid, p_device, next_coins, next_answers)
        on conflict (link_id, user_id, device_id) do update set coins = excluded.coins, answers = excluded.answers;
      b.coins_by_user := b.coins_by_user || jsonb_build_object(uid::text,
        coalesce((b.coins_by_user->>uid::text)::bigint, 0) + coin_delta);
      b.answered_by_user := b.answered_by_user || jsonb_build_object(uid::text, member_answers + answer_delta);
    end if;
  end if;
  if next_answers > old_answers then
    b.last_answered_at := event_time;
    if b.last_active_day is distinct from event_day then
      b.streak := case when b.last_active_day = event_day - 1 then b.streak + 1 else 1 end;
      b.last_active_day := event_day;
    end if;
  end if;

  if p_payload ? 'outfit' then
    b.outfit := p_payload->>'outfit';
    if b.outfit is null or b.outfit not in ('none', 'frenchBeret', 'hachimaki', 'tokyoHoodie',
                      'lederhosen', 'sombrero', 'luchadorMask', 'starCrown') then
      raise exception 'bad_outfit';
    end if;
    if b.outfit = 'starCrown' and not exists (
      select 1 from public.host_entitlements e where e.user_id = uid
        and (e.lifetime or e.valid_until > clock_timestamp())
    ) then raise exception 'outfit_requires_pro'; end if;
    b.appearance_updated_at := event_time;
  end if;

  update public.shared_blobs set outfit = b.outfit, appearance_updated_at = b.appearance_updated_at,
    coins_by_user = b.coins_by_user, answered_by_user = b.answered_by_user, streak = b.streak,
    last_active_day = b.last_active_day, last_answered_at = b.last_answered_at
  where link_id = p_link returning * into b;
  return to_jsonb(b) || jsonb_build_object('device_coins', next_coins, 'device_answers', next_answers);
end $$;

-- Transactionally record the in-app nudge, sender cooldown, and per-device outbox.
drop function if exists public.send_nudge(uuid, text);
create or replace function public.send_nudge(p_link uuid, p_kind text, p_request uuid default null) returns uuid
language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); l public.co_parent_links; event public.nudges; recipient uuid; buckets bytea[];
begin
  if uid is null then raise exception 'not_signed_in'; end if;
  if p_kind is null or p_kind not in ('missesYou', 'cheer', 'wakeUp', 'proud') then
    raise exception 'bad_kind';
  end if;
  -- Acquire both participant rows before the link so a recipient deletion
  -- cannot hold an auth row while waiting for the nudge's link lock.
  select * into l from public.co_parent_links where id = p_link and uid in (host_id, guest_id);
  if not found then raise exception 'not_found'; end if;
  perform id from auth.users where id in (l.host_id, l.guest_id) order by id for key share;
  buckets := public.lock_abuse_buckets(uid, 'nudge');
  select * into l from public.co_parent_links where id = p_link and uid in (host_id, guest_id) for update;
  if not found then raise exception 'not_found'; end if;
  if public.link_status(l) <> 'active' then raise exception 'not_active'; end if;
  if p_request is not null then
    select * into event from public.nudges where sender_id = uid and request_id = p_request;
    if found then
      if event.link_id = p_link and event.kind = p_kind then return event.id; end if;
      raise exception 'invalid_nudge_request';
    end if;
  end if;
  recipient := case when uid = l.host_id then l.guest_id else l.host_id end;
  select * into event from public.nudges where sender_id = uid
    and created_at > clock_timestamp() - interval '4 hours' order by created_at desc limit 1;
  if found then
    if p_request is null and event.link_id = p_link and event.kind = p_kind and exists (select 1 from public.nudge_deliveries
       where nudge_id = event.id and finished_at is null) then return event.id; end if;
    raise exception 'nudge_cooldown';
  end if;
  if exists (select 1 from public.abuse_windows where kind = 'nudge'
    and bucket = any(buckets) and expires_at > clock_timestamp()) then
    raise exception 'nudge_cooldown';
  end if;
  insert into public.nudges (link_id, sender_id, recipient_id, kind, created_at, request_id)
    values (p_link, uid, recipient, p_kind, clock_timestamp(), p_request) returning * into event;
  insert into public.abuse_windows (kind, bucket, expires_at)
    select 'nudge', bucket, event.created_at + interval '4 hours' from unnest(buckets) as b(bucket);
  insert into public.nudge_deliveries (nudge_id, environment, token, installation_id)
    select event.id, environment, token, installation_id from public.device_tokens where user_id = recipient;
  update public.shared_blobs set last_nudge_at = event.created_at, last_nudge_by = uid, last_nudge_kind = p_kind
    where link_id = p_link;
  return event.id;
end $$;

create or replace function public.claim_nudge_deliveries(p_event uuid, p_sender uuid)
returns setof public.nudge_deliveries
language plpgsql security definer set search_path = public as $$
declare recipient uuid;
begin
  select n.recipient_id into recipient from public.nudges n join public.co_parent_links l on l.id = n.link_id
    where n.id = p_event and (p_sender is null or n.sender_id = p_sender)
      and n.created_at > now() - interval '4 hours' and public.link_status(l) = 'active';
  if not found then return; end if;

  update public.nudge_deliveries d set finished_at = now()
    where d.nudge_id = p_event and d.finished_at is null and not exists (
      select 1 from public.device_tokens t where t.token = d.token and t.environment = d.environment
        and t.user_id = recipient and t.installation_id = d.installation_id);

  return query
    update public.nudge_deliveries d set lease_until = now() + interval '2 minutes'
      where d.id in (
        select q.id from public.nudge_deliveries q
        where q.nudge_id = p_event and q.finished_at is null and (q.lease_until is null or q.lease_until <= now())
        order by q.id limit 10 for update skip locked
      )
      returning d.*;
end $$;

create or replace function public.pending_nudge_events()
returns table (id uuid, kind text)
language sql stable security definer set search_path = public as $$
  select n.id, n.kind from public.nudges n join public.co_parent_links l on l.id = n.link_id
    where n.created_at > now() - interval '4 hours' and public.link_status(l) = 'active'
      and exists (select 1 from public.nudge_deliveries d where d.nudge_id = n.id
        and d.finished_at is null and (d.lease_until is null or d.lease_until <= now()))
    order by n.created_at limit 5
$$;

create or replace function public.finish_nudge_delivery(p_delivery uuid, p_lease timestamptz, p_status int)
returns void language plpgsql security definer set search_path = public as $$
declare d public.nudge_deliveries; recipient uuid;
begin
  update public.nudge_deliveries set lease_until = null,
    finished_at = case when p_status in (200, 410) then now() end
    where id = p_delivery and lease_until = p_lease returning * into d;
  if found and p_status = 410 then
    select recipient_id into recipient from public.nudges where id = d.nudge_id;
    delete from public.device_tokens where token = d.token and environment = d.environment
      and user_id = recipient and installation_id = d.installation_id and updated_at <= p_lease - interval '2 minutes';
  end if;
end $$;

drop function if exists public.register_device_token(text);
create or replace function public.register_device_token(p_token text, p_environment text, p_installation uuid) returns void
language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); sid uuid := (auth.jwt()->>'session_id')::uuid;
begin
  if uid is null or sid is null then raise exception 'not_signed_in'; end if;
  perform pg_advisory_xact_lock(hashtextextended('push:' || sid::text, 0));
  if exists (select 1 from public.push_signed_out_sessions where session_id = sid) then
    raise exception 'not_signed_in';
  end if;
  if p_token is null or length(p_token) not between 2 and 512
     or length(p_token) % 2 <> 0 or p_token !~ '^[0-9a-f]+$' then
    raise exception 'invalid_token';
  end if;
  delete from public.device_tokens where installation_id = p_installation
    and environment = p_environment and token <> p_token;
  insert into public.device_tokens (user_id, token, environment, installation_id, session_id)
    values (uid, p_token, p_environment, p_installation, sid)
    on conflict (environment, token) do update set user_id = excluded.user_id,
      installation_id = excluded.installation_id, session_id = excluded.session_id, updated_at = now();
end $$;

create or replace function public.unregister_device_token(p_installation uuid) returns void
language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); sid uuid := (auth.jwt()->>'session_id')::uuid;
begin
  if uid is null or sid is null then raise exception 'not_signed_in'; end if;
  perform pg_advisory_xact_lock(hashtextextended('push:' || sid::text, 0));
  insert into public.push_signed_out_sessions (session_id, user_id)
    values (sid, uid) on conflict do nothing;
  delete from public.device_tokens where user_id = uid and installation_id = p_installation and session_id = sid;
end $$;

-- ---------------------------------------------------------------- grants

revoke execute on all functions in schema public from public, anon;
grant execute on function
  public.create_invite(text, text, bigint, text),
  public.redeem_invite(text), public.approve_guest(uuid), public.decline_guest(uuid),
  public.remove_guest(uuid), public.leave_link(uuid),
  public.can_read_shared_blob(uuid), public.current_guest_link(), public.current_host_link(),
  public.merge_link_activity(uuid, uuid, jsonb), public.send_nudge(uuid, text, uuid), public.register_device_token(text, text, uuid),
  public.unregister_device_token(uuid), public.current_purchase_coverage()
  to authenticated;

revoke execute on function public.abuse_buckets(uuid), public.lock_abuse_buckets(uuid, text),
  public.prune_abuse_windows() from authenticated;
grant execute on function public.prune_abuse_windows() to service_role;

revoke execute on function public.claim_account_deletion(uuid, uuid),
  public.release_account_deletion(uuid, uuid), public.store_apple_refresh_token(uuid, text) from authenticated;
grant execute on function public.claim_account_deletion(uuid, uuid),
  public.release_account_deletion(uuid, uuid), public.store_apple_refresh_token(uuid, text) to service_role;

revoke execute on function public.prepare_account_deletion(uuid, uuid), public.end_expired_links(uuid), public.sync_link_membership(),
  public.end_guest_links_on_delete(), public.refresh_host_entitlement(uuid),
  public.record_apple_purchase(text, uuid, text, uuid, uuid, jsonb) from authenticated;
grant execute on function public.record_apple_purchase(text, uuid, text, uuid, uuid, jsonb) to service_role;

revoke execute on function public.claim_nudge_deliveries(uuid, uuid),
  public.finish_nudge_delivery(uuid, timestamptz, int), public.pending_nudge_events() from authenticated;
grant execute on function public.prepare_account_deletion(uuid, uuid), public.end_expired_links(uuid), public.claim_nudge_deliveries(uuid, uuid),
  public.finish_nudge_delivery(uuid, timestamptz, int), public.pending_nudge_events() to service_role;

commit;
