-- A provider-confirmed reversal stops reading as a valid payment.
--
-- Until now `refunded` and `charged_back` shared the `manual_review` bucket with "status we
-- do not recognise", so the aggregate could not tell a confirmed reversal from noise. Two
-- guards then correctly refused to act on it, and both are preserved here for every other
-- cause:
--
--   * `validate_order_change` treats `paid` as a terminal payment status, and
--     `v_is_aggregate_payment_change` explicitly requires `old.payment_status <> 'paid'`.
--   * `reconcile_payment_attempt_aggregate_v2` updates the attempt only
--     `where ... and status <> 'approved'`, and moves the order's payment status only for
--     `pending` and `rejected` while it is not already `paid`.
--
-- The new `reversed` aggregate state passes both, and nothing else does. An aggregate that
-- resolves to `manual_review` for any other reason still preserves an approved attempt and a
-- paid order, so noise can never un-pay an order. Only a reversal flips the order's payment
-- status to `refunded`, gated by its own `margarita.payment_reversal` flag so no other
-- writer can reach that transition.
--
-- The order's own status is deliberately untouched: no cancellation and no stock restore.
-- Whether the order is cancelled is the shop owner's decision, taken from the admin. This
-- migration only makes the payment tell the truth.
--
-- `transition_payment_attempt_v2` needs no change: its order update is already fenced by
-- `p_next_status in ('pending', 'rejected')`, so a `reversed` value never reaches the
-- `::public.payment_status` cast there.
--
-- Forward-only. Both functions are replaced whole because plpgsql bodies cannot be patched;
-- the text is taken verbatim from 202610080007 and 202610080005 with only the edits above.
-- The enum values both functions rely on land in 202611280001.

begin;

create or replace function public.validate_order_change()
returns trigger language plpgsql set search_path = ''
as $$
declare
  v_is_aggregate_payment_change boolean := new.payment_method = 'mercado_pago'
    and coalesce(current_setting('margarita.payment_aggregate_transition', true), '0') = '1'
    and old.payment_status <> 'paid' and new.payment_status in ('pending', 'rejected', 'paid')
    and new.status = old.status;
  v_is_payment_reversal boolean := new.payment_method = 'mercado_pago'
    and coalesce(current_setting('margarita.payment_reversal', true), '0') = '1'
    and old.payment_status = 'paid' and new.payment_status = 'refunded'
    and new.status = old.status;
  v_is_late_approval boolean := old.status in ('pending', 'cancelled')
    and (old.status <> 'cancelled' or old.payment_status <> 'paid')
    and new.status = 'confirmed' and new.payment_status = 'paid' and new.payment_method = 'mercado_pago'
    and coalesce(current_setting('margarita.payment_late_approval', true), '0') = '1'
    and not public.order_inventory_allocation_released(old.id);
  v_is_late_approval_review boolean := old.status = 'cancelled' and old.payment_status <> 'paid'
    and new.status = 'pending' and new.payment_status = 'paid' and new.payment_method = 'mercado_pago'
    and coalesce(current_setting('margarita.payment_late_approval_review', true), '0') = '1'
    and public.order_inventory_allocation_released(old.id);
  v_is_late_approval_manual boolean := old.status = 'pending'
    and new.status = 'pending'
    and old.payment_status <> 'paid'
    and new.payment_status = 'paid'
    and new.payment_method = 'mercado_pago'
    and old.reservation_expires_at <= statement_timestamp()
    and coalesce(current_setting('margarita.payment_late_approval_review', true), '0') = '1'
    and public.order_inventory_allocation_released(old.id);
  v_is_valid_transition boolean := false;
begin
  if tg_op = 'INSERT' then
    if new.status = 'pending' and new.payment_status = 'pending' then return new; end if;
    raise exception using errcode = '23514', message = 'Invalid initial order or payment status';
  end if;
  if (new.id, new.customer_id, new.customer_first_name, new.customer_last_name,
    new.customer_phone, new.customer_phone_normalized, new.order_number, new.subtotal,
    new.discount, new.total, new.payment_method, new.delivery_method, new.shipping_address, new.notes, new.created_at)
    is distinct from (old.id, old.customer_id, old.customer_first_name, old.customer_last_name,
    old.customer_phone, old.customer_phone_normalized, old.order_number, old.subtotal,
    old.discount, old.total, old.payment_method, old.delivery_method, old.shipping_address, old.notes, old.created_at) then
    raise exception using errcode = '55000', message = 'Historical order fields are immutable';
  end if;
  if old.status in ('picked_up', 'delivered', 'cancelled') and new.status <> old.status
    and not v_is_late_approval and not v_is_late_approval_review then
    raise exception using errcode = '23514', message = 'Terminal orders cannot be reopened';
  end if;
  if old.payment_status in ('paid', 'rejected') and new.payment_status <> old.payment_status
    and not v_is_aggregate_payment_change and not v_is_late_approval and not v_is_late_approval_review
    and not v_is_payment_reversal then
    raise exception using errcode = '23514', message = 'Terminal payment status cannot be changed';
  end if;
  if new.payment_method = 'mercado_pago'
    and old.payment_status <> 'paid' and new.payment_status = 'paid'
    and not v_is_aggregate_payment_change and not v_is_late_approval
    and not v_is_late_approval_review and not v_is_late_approval_manual then
    raise exception using errcode = '23514', message = 'Mercado Pago payment requires provider reconciliation';
  end if;
  if new.payment_method = 'mercado_pago'
    and new.status in ('confirmed', 'preparing', 'ready', 'picked_up', 'delivered')
    and new.status <> old.status
    and (new.payment_status <> 'paid' or (old.payment_status <> 'paid' and not v_is_late_approval)) then
    raise exception using errcode = '23514', message = 'Mercado Pago fulfillment requires confirmed payment';
  end if;
  if new.payment_method = 'mercado_pago'
    and new.status in ('confirmed', 'preparing', 'ready', 'picked_up', 'delivered')
    and new.status <> old.status and public.order_inventory_allocation_released(new.id) then
    raise exception using errcode = '23514', message = 'Fulfillment requires an active inventory allocation';
  end if;
  v_is_valid_transition := new.status = old.status
    or (old.status = 'pending' and new.status = 'confirmed')
    or (old.status = 'confirmed' and new.status = 'preparing')
    or (old.status = 'preparing' and new.status = 'ready')
    or (old.status = 'ready' and new.status = 'picked_up' and new.delivery_method = 'pickup')
    or (old.status = 'ready' and new.status = 'delivered' and new.delivery_method = 'shipping')
    or (new.status = 'cancelled' and old.status not in ('picked_up', 'delivered', 'cancelled'))
    or v_is_late_approval or v_is_late_approval_review;
  if not v_is_valid_transition then raise exception using errcode = '23514', message = 'Invalid order status transition'; end if;
  if new.status in ('picked_up', 'delivered') and new.payment_status <> 'paid' and not v_is_payment_reversal then
    raise exception using errcode = '23514', message = 'A completed order requires paid payment status';
  end if;
  return new;
end;
$$;

create or replace function public.reconcile_payment_attempt_aggregate_v2(p_attempt_id uuid)
returns public.payment_attempt_status
language plpgsql security definer set search_path = ''
as $$
declare
  v_attempt public.payment_attempts%rowtype;
  v_order public.orders%rowtype;
  v_transaction public.payment_transactions%rowtype;
  v_approved_amount numeric(12, 2);
  v_has_pending boolean;
  v_has_review boolean;
  v_has_reversal boolean;
  v_aggregate public.payment_attempt_status;
  v_item record;
  v_released boolean;
  v_can_re_reserve boolean := true;
  v_order_id uuid;
  v_previous_status public.payment_attempt_status;
  v_applied_status public.payment_attempt_status;
  v_effective_provider_status text;
  v_effective_provider_version bigint;
  v_effective_provider_updated_at timestamptz;
begin
  select pa.order_id into v_order_id from public.payment_attempts pa where pa.id = p_attempt_id;
  if not found then return 'manual_review'; end if;
  select * into v_order from public.orders where id = v_order_id for update;
  if not found then return 'manual_review'; end if;
  select * into v_attempt from public.payment_attempts where id = p_attempt_id for update;
  if not found or v_attempt.order_id is distinct from v_order.id then return 'manual_review'; end if;
  v_previous_status := v_attempt.status;
  select coalesce(sum(pt.amount) filter (where pt.status = 'approved'), 0), coalesce(bool_or(pt.status = 'pending'), false), coalesce(bool_or(pt.status = 'manual_review' or pt.review_required), false), coalesce(bool_or(pt.status = 'reversed'), false)
    into v_approved_amount, v_has_pending, v_has_review, v_has_reversal from public.payment_transactions pt where pt.payment_attempt_id = v_attempt.id;
  if v_has_reversal then v_aggregate := 'reversed';
  elsif v_has_review or v_approved_amount > v_order.total then v_aggregate := 'manual_review';
  elsif v_approved_amount = v_order.total then v_aggregate := 'approved';
  elsif v_has_pending then v_aggregate := 'pending';
  elsif exists (select 1 from public.payment_transactions pt where pt.payment_attempt_id = v_attempt.id and pt.status in ('rejected', 'expired')) then v_aggregate := 'rejected';
  else v_aggregate := 'manual_review'; end if;
  if v_aggregate = 'approved' then
    select * into v_transaction from public.payment_transactions where payment_attempt_id = v_attempt.id and status = 'approved' order by updated_at desc, id desc limit 1;
    v_released := public.order_inventory_allocation_released(v_order.id);
    if v_released and (v_order.status = 'pending' or (v_order.status = 'cancelled' and v_order.payment_status <> 'paid')) then
      for v_item in select oi.product_id, oi.quantity, p.stock_quantity from public.order_items oi join public.products p on p.id = oi.product_id where oi.order_id = v_order.id order by oi.product_id for update of p loop
        if v_item.stock_quantity < v_item.quantity then v_can_re_reserve := false; end if;
      end loop;
      if not v_can_re_reserve then
        update public.payment_attempts set status = 'manual_review', provider_status = 'approved', provider_updated_at = v_transaction.provider_updated_at, provider_version = v_transaction.provider_version, last_error = 'Late approval could not be re-reserved: insufficient stock' where id = v_attempt.id;
        perform set_config('margarita.payment_late_approval_review', '1', true);
        update public.orders set status = 'pending', payment_status = 'paid' where id = v_order.id;
        perform set_config('margarita.payment_late_approval_review', '0', true);
        insert into public.audit_logs (action, entity_type, entity_id, metadata) values (case when v_previous_status is distinct from 'manual_review'::public.payment_attempt_status then 'payment_status_changed' else 'payment_provider_updated' end, 'payment_attempt', v_attempt.id,
          jsonb_build_object('description', 'Transaction aggregate resolved to manual review because inventory could not be re-reserved.', 'previous_status', v_previous_status::text, 'next_status', 'manual_review', 'provider_status', coalesce(v_transaction.provider_status, 'approved'), 'provider_version', v_transaction.provider_version, 'provider_updated_at', v_transaction.provider_updated_at));
        return 'manual_review';
      end if;
      perform set_config('margarita.payment_late_approval', '1', true);
      for v_item in select oi.product_id, oi.quantity, p.stock_quantity from public.order_items oi join public.products p on p.id = oi.product_id where oi.order_id = v_order.id order by oi.product_id for update of p loop
        insert into public.inventory_movements (product_id, order_id, movement_type, quantity_delta, stock_before, stock_after, reason) values (v_item.product_id, v_order.id, 'payment_re_reserved', -v_item.quantity, v_item.stock_quantity, v_item.stock_quantity - v_item.quantity, 'late payment approval');
        update public.products set stock_quantity = stock_quantity - v_item.quantity where id = v_item.product_id;
      end loop;
      update public.orders set status = 'confirmed', payment_status = 'paid' where id = v_order.id;
      perform set_config('margarita.payment_late_approval', '0', true);
    elsif not v_released and v_order.status = 'pending' and v_order.payment_status <> 'paid'
      and v_attempt.reservation_expires_at <= statement_timestamp() then
      perform set_config('margarita.payment_late_approval', '1', true);
      update public.orders set status = 'confirmed', payment_status = 'paid' where id = v_order.id;
      perform set_config('margarita.payment_late_approval', '0', true);
    end if;
    perform set_config('margarita.payment_aggregate_transition', '1', true);
    update public.payment_attempts set provider_payment_id = v_transaction.provider_payment_id, provider_status = coalesce(v_transaction.provider_status, 'approved'), provider_updated_at = v_transaction.provider_updated_at, provider_version = v_transaction.provider_version, status = 'approved', last_error = null where id = v_attempt.id;
    v_applied_status := 'approved';
    v_effective_provider_status := coalesce(v_transaction.provider_status, 'approved'); v_effective_provider_version := v_transaction.provider_version; v_effective_provider_updated_at := v_transaction.provider_updated_at;
    update public.orders set payment_status = 'paid' where id = v_order.id and payment_status <> 'paid';
    perform set_config('margarita.payment_aggregate_transition', '0', true);
  else
    select * into v_transaction from public.payment_transactions where payment_attempt_id = v_attempt.id order by updated_at desc, id desc limit 1;
    perform set_config('margarita.payment_aggregate_transition', '1', true);
    update public.payment_attempts set status = v_aggregate, provider_payment_id = coalesce(v_transaction.provider_payment_id, provider_payment_id), provider_status = coalesce(v_transaction.provider_status, provider_status), provider_updated_at = coalesce(v_transaction.provider_updated_at, provider_updated_at), provider_version = coalesce(v_transaction.provider_version, provider_version), last_error = case when v_aggregate = 'manual_review' then coalesce(last_error, 'Payment transaction aggregate requires review') when v_aggregate = 'reversed' then coalesce(last_error, 'Payment was reversed by the provider') else null end where id = v_attempt.id and (status <> 'approved' or v_aggregate = 'reversed');
    select status into v_applied_status from public.payment_attempts where id = v_attempt.id;
    v_effective_provider_status := coalesce(v_transaction.provider_status, v_attempt.provider_status); v_effective_provider_version := coalesce(v_transaction.provider_version, v_attempt.provider_version); v_effective_provider_updated_at := coalesce(v_transaction.provider_updated_at, v_attempt.provider_updated_at);
    if v_aggregate in ('pending', 'rejected') and v_order.payment_status <> 'paid' then update public.orders set payment_status = v_aggregate::text::public.payment_status where id = v_order.id; end if;
    if v_aggregate = 'reversed' and v_order.payment_status = 'paid' then
      perform set_config('margarita.payment_reversal', '1', true);
      update public.orders set payment_status = 'refunded' where id = v_order.id;
      perform set_config('margarita.payment_reversal', '0', true);
    end if;
    perform set_config('margarita.payment_aggregate_transition', '0', true);
  end if;
  if v_previous_status is distinct from v_applied_status then
    insert into public.audit_logs (action, entity_type, entity_id, metadata) values ('payment_status_changed', 'payment_attempt', v_attempt.id,
      jsonb_build_object('description', format('Transaction aggregate changed payment attempt status from %s to %s.', v_previous_status::text, v_applied_status::text), 'previous_status', v_previous_status::text, 'next_status', v_applied_status::text, 'provider_status', v_effective_provider_status, 'provider_version', v_effective_provider_version, 'provider_updated_at', v_effective_provider_updated_at));
  else
    insert into public.audit_logs (action, entity_type, entity_id, metadata) values ('payment_provider_updated', 'payment_attempt', v_attempt.id,
      jsonb_build_object('description', 'Provider aggregate evidence updated; payment-attempt status was preserved.', 'previous_status', v_previous_status::text, 'next_status', v_applied_status::text, 'aggregate_status', v_aggregate::text, 'provider_status', v_effective_provider_status, 'provider_version', v_effective_provider_version, 'provider_updated_at', v_effective_provider_updated_at));
  end if;
  return v_aggregate;
end;
$$;

revoke execute on function public.reconcile_payment_attempt_aggregate_v2(uuid) from public, anon, authenticated;
grant execute on function public.reconcile_payment_attempt_aggregate_v2(uuid) to service_role;

commit;
