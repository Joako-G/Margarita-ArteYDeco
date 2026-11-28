-- Proves the behaviour of 202611280001 and 202611280002 against a real database.
--
-- The static assertions in payment_lock_order_contract.test.mjs only match text in the
-- migration files; they would pass even if the SQL were semantically wrong. This fixture
-- executes it: it drives an approved payment, reverses it, and checks the rows that result.
--
-- It proves, in order:
--   1. a reversal moves the attempt to 'reversed' and the order's payment status to
--      'refunded', passing the trigger that treats 'paid' as terminal;
--   2. the order's own status and the reserved stock are untouched, because cancelling is
--      the shop owner's decision, not this function's;
--   3. the reversal is audited;
--   4. a manual_review from any other cause still preserves an approved attempt and a paid
--      order, so the guard the reversal passes through was not widened for anything else;
--   5. the same paid -> refunded update is still rejected without the reversal flag, so the
--      exemption cannot be reached by ordinary writers;
--   6. a delivered order can still be refunded, which is the one other check that had to
--      admit a reversal.
--
-- Runs inside a transaction and rolls back, so it leaves no rows behind.

begin;

insert into public.settings (
  business_name, whatsapp, address, maps_url, business_hours,
  transfer_alias, transfer_cbu, bank_name
) values (
  'Reversal Test', '5493515550000', 'Test address',
  'https://maps.google.com/test', 'Mon-Fri', 'test.alias',
  '1234567890123456789012', 'Test bank'
) on conflict (singleton_key) do nothing;

set local role service_role;

do $$
declare
  v_run_id text := replace(extensions.gen_random_uuid()::text, '-', '');
  v_session uuid := extensions.gen_random_uuid();
  v_category uuid := extensions.gen_random_uuid();
  v_product uuid := extensions.gen_random_uuid();
  v_order uuid;
  v_attempt uuid;
  v_guard_order uuid;
  v_guard_attempt uuid;
  v_delivered_order uuid;
  v_delivered_attempt uuid;
  v_initial_stock integer := 8;
  v_aggregate text;
  v_attempt_status text;
  v_order_payment_status text;
  v_order_status text;
  v_last_error text;
  v_stock integer;
  v_audit_count bigint;
begin
  insert into public.guest_sessions (id, token_hash, expires_at)
  values (v_session, decode(v_run_id || v_run_id, 'hex'), statement_timestamp() + interval '1 day');
  insert into public.categories (id, name, slug, image_path, catalog_area)
  values (v_category, 'Reversal ' || v_run_id, 'reversal-' || v_run_id, 'test/reversal.webp', 'art');
  insert into public.products (id, category_id, name, slug, price, stock_quantity, image_path)
  values (v_product, v_category, 'Reversal Product ' || v_run_id, 'reversal-product-' || v_run_id, 100, v_initial_stock, 'test/product.webp');

  -- 1. An approved payment, the state a real order reaches before a refund.
  select order_id, attempt_id into v_order, v_attempt
  from public.create_order_with_payment_v2(
    v_session, 'Reversal', 'Case', '35155590001', '35155590001',
    jsonb_build_array(jsonb_build_object('product_id', v_product, 'quantity', 1)),
    'reversal-' || v_run_id || '-001', repeat('a', 64), 'sandbox', 'pickup'
  );
  insert into public.payment_transactions (
    payment_attempt_id, environment, provider_payment_id, amount, currency,
    payment_type_id, status, provider_status, provider_version
  ) values (v_attempt, 'sandbox', 'reversal-' || v_run_id, 100, 'ARS', 'debit_card', 'approved', 'approved', 1);

  select public.reconcile_payment_attempt_aggregate_v2(v_attempt)::text into v_aggregate;
  select status::text into v_attempt_status from public.payment_attempts where id = v_attempt;
  select payment_status::text into v_order_payment_status from public.orders where id = v_order;
  if v_aggregate is distinct from 'approved'
    or v_attempt_status is distinct from 'approved'
    or v_order_payment_status is distinct from 'paid' then
    raise exception 'Baseline approval mismatch: aggregate=%, attempt=%, order_payment=%',
      v_aggregate, v_attempt_status, v_order_payment_status;
  end if;

  -- The provider confirms the money went back.
  update public.payment_transactions
  set status = 'reversed', provider_status = 'refunded', provider_version = 2
  where payment_attempt_id = v_attempt;

  select public.reconcile_payment_attempt_aggregate_v2(v_attempt)::text into v_aggregate;
  select status::text, last_error into v_attempt_status, v_last_error
  from public.payment_attempts where id = v_attempt;
  select payment_status::text, status::text into v_order_payment_status, v_order_status
  from public.orders where id = v_order;
  select stock_quantity into v_stock from public.products where id = v_product;

  if v_aggregate is distinct from 'reversed' then
    raise exception 'A reversed transaction did not produce a reversed aggregate: %', v_aggregate;
  end if;
  if v_attempt_status is distinct from 'reversed' then
    raise exception 'The approved attempt was preserved against a confirmed reversal: %', v_attempt_status;
  end if;
  if v_order_payment_status is distinct from 'refunded' then
    raise exception 'The order still reads as % after the payment was reversed', v_order_payment_status;
  end if;
  if v_last_error is distinct from 'Payment was reversed by the provider' then
    raise exception 'Reversal left an unexpected last_error: %', v_last_error;
  end if;

  -- 2. The order itself is the shop owner's decision, so nothing here may move it.
  if v_order_status is distinct from 'pending' then
    raise exception 'The reversal changed the order status to %', v_order_status;
  end if;
  if v_stock is distinct from v_initial_stock - 1 then
    raise exception 'The reversal released stock: % instead of %', v_stock, v_initial_stock - 1;
  end if;

  -- 3. The reversal is on the record.
  select count(*) into v_audit_count from public.audit_logs
  where entity_type = 'payment_attempt' and entity_id = v_attempt
    and action = 'payment_status_changed'
    and metadata ->> 'next_status' = 'reversed';
  if v_audit_count < 1 then
    raise exception 'The reversal was not audited';
  end if;

  -- 4. Every other manual_review cause still preserves the approved attempt and paid order.
  select order_id, attempt_id into v_guard_order, v_guard_attempt
  from public.create_order_with_payment_v2(
    v_session, 'Guard', 'Case', '35155590002', '35155590002',
    jsonb_build_array(jsonb_build_object('product_id', v_product, 'quantity', 1)),
    'reversal-' || v_run_id || '-002', repeat('b', 64), 'sandbox', 'pickup'
  );
  insert into public.payment_transactions (
    payment_attempt_id, environment, provider_payment_id, amount, currency,
    payment_type_id, status, provider_status, provider_version
  ) values (v_guard_attempt, 'sandbox', 'guard-' || v_run_id, 100, 'ARS', 'debit_card', 'approved', 'approved', 1);
  perform public.reconcile_payment_attempt_aggregate_v2(v_guard_attempt);

  update public.payment_transactions
  set status = 'manual_review', provider_status = 'in_mediation', provider_version = 2
  where payment_attempt_id = v_guard_attempt;

  select public.reconcile_payment_attempt_aggregate_v2(v_guard_attempt)::text into v_aggregate;
  select status::text into v_attempt_status from public.payment_attempts where id = v_guard_attempt;
  select payment_status::text into v_order_payment_status from public.orders where id = v_guard_order;
  if v_aggregate is distinct from 'manual_review' then
    raise exception 'A non-reversal cause stopped resolving to manual review: %', v_aggregate;
  end if;
  if v_attempt_status is distinct from 'approved' or v_order_payment_status is distinct from 'paid' then
    raise exception 'The reversal exemption widened the guard: attempt=%, order_payment=%',
      v_attempt_status, v_order_payment_status;
  end if;

  -- 5. Without the reversal flag the same transition is still refused.
  set local role postgres;
  begin
    update public.orders set payment_status = 'refunded' where id = v_guard_order;
    raise exception 'A paid order was refunded without the reversal flag';
  exception when check_violation then null;
  end;
  if (select payment_status::text from public.orders where id = v_guard_order) is distinct from 'paid' then
    raise exception 'The refused update still changed the order';
  end if;
  set local role service_role;

  -- 6. A refund after delivery: the completed-order check had to admit it too.
  select order_id, attempt_id into v_delivered_order, v_delivered_attempt
  from public.create_order_with_payment_v2(
    v_session, 'Delivered', 'Case', '35155590003', '35155590003',
    jsonb_build_array(jsonb_build_object('product_id', v_product, 'quantity', 1)),
    'reversal-' || v_run_id || '-003', repeat('c', 64), 'sandbox', 'pickup'
  );
  insert into public.payment_transactions (
    payment_attempt_id, environment, provider_payment_id, amount, currency,
    payment_type_id, status, provider_status, provider_version
  ) values (v_delivered_attempt, 'sandbox', 'delivered-' || v_run_id, 100, 'ARS', 'debit_card', 'approved', 'approved', 1);
  perform public.reconcile_payment_attempt_aggregate_v2(v_delivered_attempt);

  set local role postgres;
  set local session_replication_role = replica;
  update public.orders set status = 'delivered', delivered_at = statement_timestamp() where id = v_delivered_order;
  set local session_replication_role = origin;
  set local role service_role;

  update public.payment_transactions
  set status = 'reversed', provider_status = 'charged_back', provider_version = 2
  where payment_attempt_id = v_delivered_attempt;

  select public.reconcile_payment_attempt_aggregate_v2(v_delivered_attempt)::text into v_aggregate;
  select payment_status::text, status::text into v_order_payment_status, v_order_status
  from public.orders where id = v_delivered_order;
  if v_aggregate is distinct from 'reversed' or v_order_payment_status is distinct from 'refunded' then
    raise exception 'A chargeback after delivery did not land: aggregate=%, order_payment=%',
      v_aggregate, v_order_payment_status;
  end if;
  if v_order_status is distinct from 'delivered' then
    raise exception 'The chargeback moved a delivered order to %', v_order_status;
  end if;
end;
$$;

rollback;
