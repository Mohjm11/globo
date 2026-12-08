-- Run on a disposable database. Pass its libpq DSN as -v test_connection=...
-- The first transaction keeps its locks until the second request is queued.
create extension if not exists dblink;
select set_config('blobo.test_connection', :'test_connection', false) as connection \gset
set statement_timeout = '15s';

create temporary table concurrency_fixture as
select gen_random_uuid() as host, gen_random_uuid() as guest, gen_random_uuid() as other_guest,
       gen_random_uuid() as receipt;
insert into auth.users (id) select unnest(array[host, guest, other_guest]) from concurrency_fixture;
insert into public.host_entitlements (user_id, lifetime) select host, true from concurrency_fixture;

do $$
declare
  host constant uuid := (select f.host from concurrency_fixture f);
  guest constant uuid := (select f.guest from concurrency_fixture f);
  other_guest constant uuid := (select f.other_guest from concurrency_fixture f);
  receipt constant uuid := (select f.receipt from concurrency_fixture f);
  first_lease constant uuid := gen_random_uuid();
  next_lease constant uuid := gen_random_uuid();
  l public.co_parent_links;
  result jsonb;
  nudge uuid;
  retry uuid;
  claimed boolean;
  second_pid integer;
  wait_until timestamptz;
begin
  perform dblink_connect('first', current_setting('blobo.test_connection'));
  perform dblink_connect('second', current_setting('blobo.test_connection'));
  select pid into second_pid from dblink('second', 'select pg_backend_pid()') as r(pid integer);
  perform dblink_exec('first', 'set role authenticated');
  perform dblink_exec('second', 'set role authenticated');

  perform dblink_exec('first', format('set request.jwt.claim.sub = %L', host));
  select row_value::jsonb into result from dblink('first',
    $query$select to_jsonb(public.create_invite('Mochi','none',1,'french'))$query$) as r(row_value text);
  l.id := (result->>'id')::uuid;
  l.invite_code := result->>'invite_code';

  perform dblink_exec('first', format('set request.jwt.claim.sub = %L', guest));
  perform dblink_exec('second', format('set request.jwt.claim.sub = %L', other_guest));
  perform dblink_exec('first', 'begin');
  select value into result from dblink('first', format('select public.redeem_invite(%L)', l.invite_code)) as r(value jsonb);
  assert result = '{"error":null}'::jsonb;
  perform dblink_send_query('second', format('select public.redeem_invite(%L)', l.invite_code));
  wait_until := clock_timestamp() + interval '3 seconds';
  loop
    perform pg_stat_clear_snapshot();
    exit when (select wait_event_type = 'Lock' from pg_stat_activity where pid = second_pid);
    assert clock_timestamp() < wait_until, 'parallel redemption did not wait on the first transaction';
    perform pg_sleep(0.01);
  end loop;
  perform dblink_exec('first', 'commit');
  select value into result from dblink_get_result('second') as r(value jsonb);
  assert result->>'error' = 'invalid_code';
  perform * from dblink_get_result('second') as r(value jsonb);
  assert (select guest_id from public.co_parent_links where id = l.id) = guest;

  perform dblink_exec('first', format('set request.jwt.claim.sub = %L', host));
  perform dblink_exec('second', format('set request.jwt.claim.sub = %L', host));
  perform dblink_exec('first', 'begin');
  perform * from dblink('first', format('select public.approve_guest(%L)', l.id)) as r(value text);
  perform dblink_send_query('second', format('select public.approve_guest(%L)', l.id));
  perform dblink_exec('first', 'commit');
  perform * from dblink_get_result('second') as r(value text);
  perform * from dblink_get_result('second') as r(value text);
  assert (select guest_approved_at is not null from public.co_parent_links where id = l.id);

  perform dblink_exec('first', format('set request.jwt.claim.sub = %L', guest));
  perform dblink_exec('second', format('set request.jwt.claim.sub = %L', guest));
  perform dblink_exec('first', 'begin');
  perform * from dblink('first', format('select public.merge_link_activity(%L,%L,%L)', l.id, receipt,
    '{"coins":15,"answers":2}')) as r(value jsonb);
  perform dblink_send_query('second', format('select public.merge_link_activity(%L,%L,%L)', l.id, receipt,
    '{"coins":10,"answers":1}'));
  perform dblink_exec('first', 'commit');
  select value into result from dblink_get_result('second') as r(value jsonb);
  perform * from dblink_get_result('second') as r(value jsonb);
  assert result->>'device_coins' = '15';
  assert result->>'device_answers' = '2';
  assert result->'answered_by_user'->>guest::text = '2';

  perform dblink_exec('first', 'begin');
  select value into nudge from dblink('first',
    format('select public.send_nudge(%L,%L,%L)', l.id, 'cheer', receipt)) as r(value uuid);
  perform dblink_send_query('second', format('select public.send_nudge(%L,%L,%L)', l.id, 'cheer', receipt));
  perform dblink_exec('first', 'commit');
  select value into retry from dblink_get_result('second') as r(value uuid);
  perform * from dblink_get_result('second') as r(value uuid);
  assert retry = nudge;
  assert (select count(*) from public.nudges where sender_id = guest) = 1;

  perform dblink_exec('first', 'reset role');
  perform dblink_exec('second', 'reset role');
  perform dblink_exec('first', 'set role service_role');
  perform dblink_exec('second', 'set role service_role');
  perform * from dblink('first', format('select public.prepare_account_deletion(%L,%L)', receipt, guest))
    as r(value boolean);
  perform * from dblink('first', format('select public.store_apple_refresh_token(%L,%L)', guest, 'test-token'))
    as r(value boolean);
  perform dblink_exec('first', 'begin');
  select value into claimed from dblink('first', format('select public.claim_account_deletion(%L,%L)', guest, first_lease))
    as r(value boolean);
  assert claimed;
  perform dblink_send_query('second', format('select public.claim_account_deletion(%L,%L)', guest, next_lease));
  perform dblink_exec('first', 'commit');
  select value into claimed from dblink_get_result('second') as r(value boolean);
  perform * from dblink_get_result('second') as r(value boolean);
  assert not claimed;
  assert not public.store_apple_refresh_token(guest, 'new-test-token');
  assert not has_function_privilege('authenticated', 'public.claim_account_deletion(uuid,uuid)', 'execute');
  assert not has_function_privilege('authenticated', 'public.store_apple_refresh_token(uuid,text)', 'execute');
  begin
    delete from auth.users where id = guest;
    raise exception 'deleted an Apple account without revocation';
  exception when raise_exception then
    assert sqlerrm = 'apple_revocation_pending';
  end;

  perform public.release_account_deletion(guest, next_lease);
  assert exists (select 1 from public.account_deletion_leases where user_id = guest and lease_id = first_lease);
  update public.apple_tokens set revoked_at = now() where user_id = guest;
  delete from auth.users where id = guest;
  assert public.prepare_account_deletion(receipt, guest);
  assert not exists (select 1 from public.account_deletion_leases where user_id = guest);
  assert not exists (select 1 from public.apple_tokens where user_id = guest);

  perform dblink_disconnect('first');
  perform dblink_disconnect('second');
end $$;

delete from auth.users where id in (select unnest(array[host, guest, other_guest]) from concurrency_fixture);
delete from public.account_deletion_receipts where id in (select receipt from concurrency_fixture);
delete from public.abuse_windows where bucket in (
  select unnest(public.abuse_buckets(user_id))
  from concurrency_fixture cross join lateral unnest(array[host, guest, other_guest]) as fixture(user_id)
);
drop table concurrency_fixture;
