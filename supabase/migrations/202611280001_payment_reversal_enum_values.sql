-- Adds the two enum values a provider-confirmed reversal needs, and nothing else.
--
-- `refunded` and `charged_back` currently fall through `normalizeProviderState`'s default
-- branch into `manual_review`, which shares a bucket with "status we do not recognise".
-- They are not the same thing: a reversal is a fact the provider confirmed, while an
-- unrecognised status is uncertainty. Because that bucket is shared, the aggregate cannot
-- tell them apart, and its guards correctly refuse to un-pay an approved order on what
-- might be noise. Giving a reversal its own value is what lets the next migration admit it
-- through those guards while leaving every other `manual_review` path untouched.
--
-- `alter type ... add value` cannot be used in the same transaction that consumes the new
-- value, so this migration adds the values and stops. The aggregate that uses them lands in
-- 202611280002. This repository already carries 202609270001_payment_re_reserved_enum.sql
-- and 202610080002_fix_payment_status_enum_cross_cast.sql from that same constraint, and
-- this file follows the first one's shape: bare statements, no transaction wrapper.
--
-- Forward-only. Nothing is renamed, removed or reordered, and no row is touched: adding a
-- value to an enum leaves every existing value at its own position, so stored data and the
-- casts in `202610080002` keep working unchanged.

alter type public.payment_attempt_status add value if not exists 'reversed';

alter type public.payment_status add value if not exists 'refunded';
