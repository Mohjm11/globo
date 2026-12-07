-- Run after schema.sql on a disposable Supabase database as postgres.
begin;
insert into auth.users (id) values
  ('0a000000-0000-0000-0000-000000000001'),
  ('0a000000-0000-0000-0000-000000000002');
insert into public.host_entitlements (user_id, lifetime) values
  ('0a000000-0000-0000-0000-000000000001', true),
  ('0a000000-0000-0000-0000-000000000002', true);

do $$
declare
  host constant uuid := '0a000000-0000-0000-0000-000000000001';
  guest constant uuid := '0a000000-0000-0000-0000-000000000002';
  device1 constant uuid := '0a000000-0000-0000-0000-000000000003';
  device2 constant uuid := '0a000000-0000-0000-0000-000000000004';
  receipt constant uuid := '0a000000-0000-0000-0000-000000000005';
  recreated_guest constant uuid := '0a000000-0000-0000-0000-000000000006';
  recreated_host constant uuid := '0a000000-0000-0000-0000-000000000007';
  result jsonb;
  payload jsonb;
  l public.co_parent_links;
  n uuid;
  second_link uuid;
begin
  insert into auth.identities (provider, provider_id, user_id, identity_data) values
    ('apple', 'test-guest-subject', guest, '{"sub":"test-guest-subject"}'),
    ('apple', 'test-host-subject', host, '{"sub":"test-host-subject"}');
  perform set_config('request.jwt.claim.sub', host::text, true);
  l := public.create_invite('Mochi', 'none', 0, 'french');
  perform set_config('request.jwt.claim.sub', guest::text, true);
  assert public.redeem_invite(l.invite_code)->>'error' is null;
  begin
    perform public.create_invite('Mochi', 'none', 0, 'french');
    raise exception 'allowed two roles in different links';
  exception when raise_exception then
    assert sqlerrm = 'slot_in_use';
  end;
  perform set_config('request.jwt.claim.sub', host::text, true);
  perform public.approve_guest(l.id);

  perform set_config('request.jwt.claim.sub', guest::text, true);
  result := public.merge_link_activity(l.id, device1, '{"coins":5,"answers":1,"last_answered_at":"2999-01-01"}');
  perform public.merge_link_activity(l.id, device1, '{"coins":5,"answers":1}');
  result := public.merge_link_activity(l.id, device2, '{"coins":5,"answers":2}');
  assert (result->'coins_by_user'->>guest::text)::int = 10;
  assert (result->'answered_by_user'->>guest::text)::int = 3;
  assert (result->>'last_answered_at')::timestamptz < now() + interval '1 minute';

  foreach payload in array array[
    '{"coins":5,"answers":1.5}'::jsonb, '{"coins":"5","answers":1}', '{"coins":null,"answers":1}',
    '{"coins":-5,"answers":1}', '{"coins":5}', '{"coins":999999999999999999999,"answers":10}',
    '{"coins":10,"answers":1}', '{"coins":1010,"answers":2}', '{"coins":5,"answers":192}'
  ] loop
    begin
      perform public.merge_link_activity(l.id, device1, payload);
      raise exception 'accepted invalid activity %', payload;
    exception when raise_exception then
      assert sqlerrm = 'invalid_activity';
    end;
  end loop;
  begin
    perform public.merge_link_activity(l.id, gen_random_uuid(), '{"coins":0,"answers":192}');
    raise exception 'new device bypassed the member answer bound';
  exception when raise_exception then
    assert sqlerrm = 'invalid_activity';
  end;
  result := public.merge_link_activity(l.id, device1, '{"coins":0,"answers":0}');
  assert (result->>'device_answers')::int = 1;
  assert (result->'coins_by_user'->>guest::text)::int = 10;
  assert (result->'answered_by_user'->>guest::text)::int = 3;

  -- Each sender can nudge independently; alternating senders cannot bypass the cooldown.
  insert into public.device_tokens(user_id, environment, installation_id, token, session_id) values
    (host, 'production', device1, 'deadbeef', device2);
  n := public.send_nudge(l.id, 'cheer');
  assert public.send_nudge(l.id, 'cheer') = n;
  assert (select count(*) from public.claim_nudge_deliveries(n, guest)) = 1;
  assert (select count(*) from public.claim_nudge_deliveries(n, guest)) = 0;
  perform set_config('request.jwt.claim.sub', host::text, true);
  assert public.send_nudge(l.id, 'proud') <> n;
  perform set_config('request.jwt.claim.sub', guest::text, true);
  begin
    perform public.send_nudge(l.id, 'wakeUp');
    raise exception 'allowed repeat sender';
  exception when raise_exception then
    assert sqlerrm = 'nudge_cooldown';
  end;

  -- Use a separate ended link to check that the sender cooldown spans memberships.
  insert into public.co_parent_links(host_id, revoked_at) values (host, now()) returning id into second_link;
  update public.nudges set link_id = second_link where id = n;
  begin
    perform public.send_nudge(l.id, 'cheer');
    raise exception 'allowed sender to reset cooldown by changing links';
  exception when raise_exception then
    assert sqlerrm = 'nudge_cooldown';
  end;
  update public.nudges set link_id = l.id where id = n;

  -- Bind the token to one user in each APNs environment and block late callbacks on sign-out.
  perform set_config('request.jwt.claims', jsonb_build_object('session_id', device1)::text, true);
  perform public.register_device_token('deadbeef', 'production', device2);
  assert (select user_id = guest from public.device_tokens where token = 'deadbeef' and environment = 'production');
  perform public.unregister_device_token(device2);
  assert not exists (select 1 from public.device_tokens where token = 'deadbeef' and environment = 'production');
  begin
    perform public.register_device_token('deadbeef', 'production', device2);
    raise exception 'accepted a registration after sign-out';
  exception when raise_exception then
    assert sqlerrm = 'not_signed_in';
  end;

  perform set_config('request.jwt.claims', jsonb_build_object('session_id', device2)::text, true);
  perform public.register_device_token('deadbeef', 'production', device2);
  perform set_config('request.jwt.claims', jsonb_build_object('session_id', device1)::text, true);
  perform public.unregister_device_token(device2);
  assert (select session_id = device2 from public.device_tokens where token = 'deadbeef' and environment = 'production');

  for i in 1..4 loop
    assert public.redeem_invite('invalid')->>'error' = 'invalid_code';
  end loop;
  assert public.prepare_account_deletion(receipt, guest);
  assert public.prepare_account_deletion(receipt, guest);
  assert not public.prepare_account_deletion(receipt, host);
  delete from auth.users where id = guest;
  assert (select not (coins_by_user ? guest::text) and not (answered_by_user ? guest::text)
    from public.shared_blobs where link_id = l.id);
  assert (select completed_at is not null from public.account_deletion_receipts where id = receipt);
  assert not exists (select 1 from public.link_memberships where link_id = l.id);

  -- Force a retention boundary and verify that the expired slot can be reused.
  update public.co_parent_links set guest_left_at = now() - interval '8 days' where id = l.id;
  perform set_config('request.jwt.claim.sub', host::text, true);
  l := public.create_invite('Another', 'none', 0, 'french');
  update public.co_parent_links set invite_expires_at = now() - interval '1 day' where id = l.id;
  assert public.current_host_link() is null;
  assert (select expired_at is not null from public.co_parent_links where id = l.id);
  l := public.create_invite('Fresh', 'none', 0, 'french');

  -- A new auth UUID with the same verified Apple subject inherits both remaining windows.
  insert into auth.users (id) values (recreated_guest);
  insert into auth.identities (provider, provider_id, user_id, identity_data)
    values ('apple', 'test-guest-subject', recreated_guest, '{"sub":"test-guest-subject"}');
  perform set_config('request.jwt.claim.sub', recreated_guest::text, true);
  assert public.redeem_invite(l.invite_code)->>'error' = 'rate_limited';
  update public.abuse_windows set expires_at = expires_at - interval '10 minutes' where kind = 'redeem';
  perform public.prune_abuse_windows();
  assert not exists (select 1 from public.abuse_windows where expires_at <= statement_timestamp());
  assert public.redeem_invite(l.invite_code)->>'error' is null;
  perform set_config('request.jwt.claim.sub', host::text, true);
  perform public.approve_guest(l.id);
  perform set_config('request.jwt.claim.sub', recreated_guest::text, true);
  begin
    perform public.send_nudge(l.id, 'cheer');
    raise exception 'account recreation reset nudge cooldown';
  exception when raise_exception then
    assert sqlerrm = 'nudge_cooldown';
  end;
  update public.abuse_windows set expires_at = expires_at - interval '4 hours' where kind = 'nudge';
  assert public.send_nudge(l.id, 'cheer') <> n;

  delete from auth.users where id = host;
  insert into auth.users (id) values (recreated_host);
  insert into auth.identities (provider, provider_id, user_id, identity_data)
    values ('apple', 'test-host-subject', recreated_host, '{"sub":"test-host-subject"}');
  insert into public.host_entitlements (user_id, lifetime) values (recreated_host, true);
  perform set_config('request.jwt.claim.sub', recreated_host::text, true);
  begin
    perform public.create_invite('Recreated', 'none', 0, 'french');
    raise exception 'account recreation reset host invite cooldown';
  exception when raise_exception then
    assert sqlerrm = 'cooldown';
  end;
  update public.abuse_windows set expires_at = expires_at - interval '168 hours' where kind = 'host_invite';
  perform public.create_invite('Ready', 'none', 0, 'french');
end $$;
rollback;
