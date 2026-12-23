\set ON_ERROR_STOP on
BEGIN;
DO $test$
DECLARE role_name text; key uuid; result jsonb; claim uuid;
BEGIN
 FOREACH role_name IN ARRAY ARRAY['anon','authenticated'] LOOP
  IF has_function_privilege(role_name,'public.sms_booking_claim_owner_notice(uuid)','EXECUTE')
  OR has_function_privilege(role_name,'public.sms_booking_finish_owner_notice(uuid,uuid,boolean)','EXECUTE')
  OR has_table_privilege(role_name,'public.sms_booking_owner_notice','SELECT')
  THEN RAISE EXCEPTION 'Unauthorized permissions: %',role_name; END IF;
 END LOOP;
 IF NOT has_function_privilege('service_role','public.sms_booking_claim_owner_notice(uuid)','EXECUTE')
 OR NOT has_function_privilege('service_role','public.sms_booking_finish_owner_notice(uuid,uuid,boolean)','EXECUTE')
 OR has_table_privilege('service_role','public.sms_booking_owner_notice','INSERT')
 THEN RAISE EXCEPTION 'Incorrect service permissions'; END IF;
 -- Wrong-state, cancelled, stale and past reservations must not send.
 FOREACH key IN ARRAY ARRAY[
   '20000000-0000-4000-8000-000000000002'::uuid,
   '20000000-0000-4000-8000-000000000003'::uuid,
   '20000000-0000-4000-8000-000000000004'::uuid,
   '20000000-0000-4000-8000-000000000005'::uuid,
   'ffffffff-ffff-4fff-8fff-ffffffffffff'::uuid] LOOP
  IF public.sms_booking_claim_owner_notice(key) IS NOT NULL THEN RAISE EXCEPTION 'Invalid booking claim: %',key; END IF;
 END LOOP;
 key:='20000000-0000-4000-8000-000000000001';
 result:=public.sms_booking_claim_owner_notice(key);
 IF result IS NULL OR result->>'date'<>to_char((clock_timestamp() AT TIME ZONE 'Asia/Tokyo')::date+3,'YYYY-MM-DD')
 OR result->>'time'<>'01:00' OR (result->>'amount')::int<>14000 OR (result->>'minutes')::int<>60
 OR result ? 'phone' OR result ? 'private_token' THEN RAISE EXCEPTION 'Invalid notification amount/date/fields: %',result; END IF;
 claim:=(result->>'send_claim')::uuid;
 IF public.sms_booking_claim_owner_notice(key) IS NOT NULL THEN RAISE EXCEPTION 'Duplicate before finish'; END IF;
 BEGIN
  PERFORM public.sms_booking_finish_owner_notice(key,gen_random_uuid(),true);
  RAISE EXCEPTION 'Wrong claim accepted' USING ERRCODE='XX000';
 EXCEPTION WHEN raise_exception THEN NULL;
 END;
 PERFORM public.sms_booking_finish_owner_notice(key,claim,true);
 IF (SELECT state FROM public.sms_booking_owner_notice WHERE attempt_id=key)<>'accepted'
 OR public.sms_booking_claim_owner_notice(key) IS NOT NULL THEN RAISE EXCEPTION 'Duplicate after successful send'; END IF;
 key:='20000000-0000-4000-8000-000000000006';
 result:=public.sms_booking_claim_owner_notice(key);
 PERFORM public.sms_booking_finish_owner_notice(key,(result->>'send_claim')::uuid,false);
 IF (SELECT state FROM public.sms_booking_owner_notice WHERE attempt_id=key)<>'unknown'
 OR public.sms_booking_claim_owner_notice(key) IS NOT NULL THEN RAISE EXCEPTION 'Duplicate after unknown outcome'; END IF;
 RAISE NOTICE 'Owner notification DB: permissions, invalid bookings, midnight offset, price, claim and no-retry PASS';
END
$test$;
ROLLBACK;
-- Actual service-role invocation (security definer) must work without table access.
SET ROLE service_role;
SELECT public.sms_booking_claim_owner_notice('20000000-0000-4000-8000-000000000001') AS claimed \gset
RESET ROLE;
DO $test$
BEGIN
 IF (SELECT state FROM public.sms_booking_owner_notice WHERE attempt_id='20000000-0000-4000-8000-000000000001') IS DISTINCT FROM 'processing'
 THEN RAISE EXCEPTION 'Service role invocation failed'; END IF;
END
$test$;
