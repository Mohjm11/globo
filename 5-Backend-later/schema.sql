-- Blob Co-Parenting backend: Supabase (Postgres). Paste into the SQL editor and run once.
-- Cross-platform (iOS now, Android later). Rules are enforced HERE, not just in the app.
-- Policies: nobody can write tables directly; all writes go through the RPCs below.

create extension if not exists pgcrypto;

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

create table if not exists public.redeem_attempts (
  id bigserial primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  at timestamptz not null default now()
);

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

drop policy if exists "own profile" on public.profiles;
create policy "own profile" on public.profiles for select using (id = auth.uid());

drop policy if exists "participants read links" on public.co_parent_links;
create policy "participants read links" on public.co_parent_links
  for select using (auth.uid() = host_id or auth.uid() = guest_id);

drop policy if exists "participants read blob" on public.shared_blobs;
create policy "participants read blob" on public.shared_blobs
  for select using (exists (select 1 from public.co_parent_links l
                            where l.id = link_id and (auth.uid() = l.host_id or auth.uid() = l.guest_id)));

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
    when l.pro_revoked_at is not null then 'frozen'
    when l.host_pro_lifetime or coalesce(l.host_pro_valid_until, '-infinity') >= now() then 'active'
    when coalesce(l.host_pro_valid_until, '-infinity') + interval '7 days' >= now() then 'grace'
    else 'frozen'
  end
$$;

create or replace function public.jsonb_max_merge(a jsonb, b jsonb) returns jsonb
language sql immutable as $$
  select coalesce(jsonb_object_agg(k, greatest(coalesce((a->>k)::bigint, 0), coalesce((b->>k)::bigint, 0))), '{}'::jsonb)
  from (select jsonb_object_keys(coalesce(a,'{}'::jsonb)) as k union select jsonb_object_keys(coalesce(b,'{}'::jsonb))) keys
$$;

-- ---------------------------------------------------------------- RPCs

create or replace function public.create_invite(
  p_valid_until timestamptz, p_lifetime boolean,
  p_name text, p_outfit text, p_skin_hex bigint, p_language text)
returns public.co_parent_links
language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); l public.co_parent_links; code text; last_end timestamptz;
begin
  if uid is null then raise exception 'not_signed_in'; end if;
  if not p_lifetime and (p_valid_until is null or p_valid_until < now()) then raise exception 'host_not_pro'; end if;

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
    exit when not exists (select 1 from public.co_parent_links where invite_code = code);
  end loop;

  insert into public.co_parent_links (host_id, invite_code, invite_expires_at, host_pro_valid_until, host_pro_lifetime)
  values (uid, code, now() + interval '30 minutes', p_valid_until, p_lifetime)
  returning * into l;

  insert into public.shared_blobs (link_id, name, outfit, skin_hex, language)
  values (l.id, left(coalesce(nullif(p_name, ''), 'Mochi'), 16), p_outfit, p_skin_hex, p_language);
  return l;
end $$;

create or replace function public.redeem_invite(p_code text)
returns public.co_parent_links
language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); l public.co_parent_links;
begin
  if uid is null then raise exception 'not_signed_in'; end if;
  if (select count(*) from public.redeem_attempts where user_id = uid and at > now() - interval '10 minutes') >= 5 then
    raise exception 'rate_limited';
  end if;
  insert into public.redeem_attempts (user_id) values (uid);

  select * into l from public.co_parent_links where invite_code = p_code for update;
  if not found then raise exception 'invalid_code'; end if;
  if l.guest_id is not null then raise exception 'already_claimed'; end if;
  if l.invite_expires_at is null or l.invite_expires_at <= now() then raise exception 'expired'; end if;
  if l.host_id = uid then raise exception 'is_host'; end if;
  if exists (select 1 from public.co_parent_links
              where guest_id = uid and revoked_at is null and guest_left_at is null and host_deleted_at is null) then
    raise exception 'already_in_link';
  end if;
  if l.pro_revoked_at is not null
     or not (l.host_pro_lifetime or coalesce(l.host_pro_valid_until, '-infinity') >= now()) then
    raise exception 'host_pro_lapsed';
  end if;

  update public.co_parent_links
     set guest_id = uid, guest_requested_at = now(), invite_code = null, invite_expires_at = null
   where id = l.id returning * into l;
  return l;
end $$;

create or replace function public.approve_guest(p_link uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  update public.co_parent_links set guest_approved_at = now()
   where id = p_link and host_id = auth.uid() and guest_id is not null and guest_approved_at is null;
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

-- Host device publishes its Pro status. (Also updated server-side by app-store-notifications.)
create or replace function public.refresh_host_entitlement(
  p_valid_until timestamptz, p_lifetime boolean, p_is_pro boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  update public.co_parent_links
     set host_pro_valid_until = p_valid_until, host_pro_lifetime = p_lifetime,
         host_pro_refreshed_at = now(),
         pro_revoked_at = case when p_is_pro then null else pro_revoked_at end
   where host_id = auth.uid() and revoked_at is null and guest_left_at is null and host_deleted_at is null;
end $$;

create or replace function public.mark_host_pro_revoked() returns void
language plpgsql security definer set search_path = public as $$
begin
  update public.co_parent_links set pro_revoked_at = now()
   where host_id = auth.uid() and revoked_at is null and guest_left_at is null and host_deleted_at is null;
end $$;

-- Conflict-free merge: per-user counters only grow; users can only write THEIR OWN counter key.
create or replace function public.merge_shared_blob(p_link uuid, p_payload jsonb)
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
  select * into l from public.co_parent_links where id = p_link and uid in (host_id, guest_id);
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
  public.create_invite(timestamptz, boolean, text, text, bigint, text),
  public.redeem_invite(text), public.approve_guest(uuid), public.decline_guest(uuid),
  public.remove_guest(uuid), public.leave_link(uuid),
  public.refresh_host_entitlement(timestamptz, boolean, boolean), public.mark_host_pro_revoked(),
  public.merge_shared_blob(uuid, jsonb), public.send_nudge(uuid, text), public.register_device_token(text)
  to authenticated;
