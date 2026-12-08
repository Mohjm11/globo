-- Run against a disposable Supabase database as the database owner.
begin;

insert into auth.users (id) values
  ('9f000000-0000-0000-0000-000000000001'),
  ('9f000000-0000-0000-0000-000000000002'),
  ('9f000000-0000-0000-0000-000000000003');

do $$
declare
  host constant uuid := '9f000000-0000-0000-0000-000000000001';
  guest constant uuid := '9f000000-0000-0000-0000-000000000002';
  other_guest constant uuid := '9f000000-0000-0000-0000-000000000003';
  device constant uuid := '9f000000-0000-0000-0000-000000000010';
  receipt constant uuid := '9f000000-0000-0000-0000-000000000100';
  link public.co_parent_links;
  tx jsonb := jsonb_build_array(jsonb_build_object(
    'transaction_id', '90001', 'product_id', 'pro.lifetime', 'lifetime', true,
    'upgraded', false, 'signed_at', now() - interval '2 days'));
  refund jsonb;
  coverage jsonb := jsonb_build_array(jsonb_build_object(
    'transaction_id', '90002', 'product_id', 'pro.annual', 'lifetime', false,
    'upgraded', false, 'expires_at', now() + interval '1 year', 'signed_at', now()));
begin
  assert to_regprocedure('public.create_invite(timestamptz,boolean,text,text,bigint,text)') is null;
  assert to_regprocedure('public.refresh_host_entitlement(timestamptz,boolean,boolean)') is null;
  assert to_regprocedure('public.mark_host_pro_revoked()') is null;
  assert not has_function_privilege('authenticated', 'public.refresh_host_entitlement(uuid)', 'execute');
  assert not has_function_privilege('authenticated',
    'public.record_apple_purchase(text,uuid,text,uuid,uuid,jsonb)', 'execute');
  assert not has_table_privilege('authenticated', 'public.host_entitlements', 'update');

  assert not has_table_privilege('authenticated', 'public.apple_tokens', 'select');
  assert has_table_privilege('service_role', 'public.apple_tokens', 'select');
  assert has_table_privilege('service_role', 'public.apple_tokens', 'update');
  assert has_table_privilege('service_role', 'public.account_deletion_receipts', 'select');
  assert has_table_privilege('service_role', 'public.nudge_deliveries', 'select');

  -- A tokenless notification survives and its lineage can be associated only once.
  begin
    perform public.record_apple_purchase('Sandbox', receipt, '90001', null, null, '[{}]');
    raise exception 'invalid transaction unexpectedly persisted';
  exception when not_null_violation then
    assert not exists (select 1 from public.apple_notifications where notification_uuid = receipt);
    assert not exists (select 1 from public.apple_purchase_lineages where original_transaction_id = '90001');
  end;
  assert public.record_apple_purchase('Sandbox', receipt, '90001', null, null, tx) = 'recorded';
  assert public.record_apple_purchase('Sandbox', receipt, '90001', null, null, tx) = 'duplicate';
  assert not exists (select 1 from public.host_entitlements where user_id = host);
  assert public.record_apple_purchase('Sandbox', null, '90001', null, host, tx) = 'recorded';
  assert public.record_apple_purchase('Sandbox', null, '90001', null, other_guest, tx) = 'purchase_already_linked';

  set local role authenticated;
  perform set_config('request.jwt.claim.sub', other_guest::text, true);
  assert not exists (select 1 from public.current_purchase_coverage());
  begin
    perform public.create_invite('Mochi', 'none', 1, 'french');
    raise exception 'create_invite accepted a host without verified Pro';
  exception when raise_exception then
    if sqlerrm <> 'host_not_pro' then raise; end if;
  end;
  perform set_config('request.jwt.claim.sub', host::text, true);
  assert (select count(*) from public.current_purchase_coverage()
    where environment = 'Sandbox' and original_transaction_id = '90001' and valid_until is null) = 1;
  link := public.create_invite('Mochi', 'none', 1, 'french');

  perform set_config('request.jwt.claim.sub', other_guest::text, true);
  for i in 1..5 loop
    assert public.redeem_invite('invalid')->>'error' = 'invalid_code';
  end loop;
  assert public.redeem_invite(link.invite_code)->>'error' = 'rate_limited';

  perform set_config('request.jwt.claim.sub', guest::text, true);
  assert public.redeem_invite(link.invite_code) = '{"error":null}'::jsonb;
  assert public.current_guest_link()->>'status' = 'awaiting_approval';
  assert public.current_guest_link()->>'shared_blobs' is null;
  assert not exists (select 1 from public.co_parent_links where id = link.id);
  assert not exists (select 1 from public.shared_blobs where link_id = link.id);

  -- A refund between redemption and approval must prevent activation.
  reset role;
  update public.host_entitlements set lifetime = false, valid_until = now() - interval '1 day'
    where user_id = host;
  set local role authenticated;
  perform set_config('request.jwt.claim.sub', host::text, true);
  begin
    perform public.approve_guest(link.id);
    raise exception 'approval accepted a lapsed host';
  exception when raise_exception then
    if sqlerrm <> 'not_found' then raise; end if;
  end;
  reset role;
  perform public.refresh_host_entitlement(host);
  set local role authenticated;
  perform public.approve_guest(link.id);
  assert public.merge_link_activity(link.id, device, '{"outfit":"starCrown"}')->>'outfit' = 'starCrown';
  perform set_config('request.jwt.claim.sub', guest::text, true);
  begin
    perform public.merge_link_activity(link.id, device, '{"outfit":"starCrown"}');
    raise exception 'VIP outfit accepted for a free guest';
  exception when raise_exception then
    if sqlerrm <> 'outfit_requires_pro' then raise; end if;
  end;
  assert public.merge_link_activity(link.id, device, '{"outfit":"none"}')->>'outfit' = 'none';
  assert exists (select 1 from public.shared_blobs where link_id = link.id);
  assert public.current_guest_link()->>'status' = 'active';
  reset role;

  refund := jsonb_build_array(tx->0 || jsonb_build_object('revoked_at', now(), 'signed_at', now()));
  assert public.record_apple_purchase('Sandbox', null, '90001', null, null, refund) = 'recorded';
  assert public.record_apple_purchase('Sandbox', null, '90001', null, null, tx) = 'recorded';
  assert (select not lifetime from public.host_entitlements where user_id = host);
  assert (select count(*) from public.abuse_windows where kind = 'redeem'
    and bucket = any(public.abuse_buckets(other_guest))) = 5;

  set local role authenticated;
  perform set_config('request.jwt.claim.sub', host::text, true);
  assert not exists (select 1 from public.current_purchase_coverage());
  perform set_config('request.jwt.claim.sub', guest::text, true);
  assert public.current_guest_link()->>'status' = 'frozen';
  assert not exists (select 1 from public.shared_blobs where link_id = link.id);
  reset role;

  -- Another valid product still provides coverage despite the refund.
  assert public.record_apple_purchase('Sandbox', null, '90002', host, null, coverage) = 'recorded';
  set local role authenticated;
  assert public.current_guest_link()->>'status' = 'active';
  perform public.leave_link(link.id);
  assert public.current_guest_link() is null;
  assert not exists (select 1 from public.shared_blobs where link_id = link.id);
  assert not exists (select 1 from public.co_parent_links where id = link.id);
end $$;

rollback;
