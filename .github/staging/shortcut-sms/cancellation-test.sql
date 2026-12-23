\set ON_ERROR_STOP on
BEGIN;
DO $test$
DECLARE key text; token text; code text; msg text; result jsonb; before_result jsonb;
 rid uuid; t timestamp; future timestamp; i integer; hash bytea;
BEGIN
 PERFORM set_config('test.is_admin','yes',true);
 key:=public.admin_rotate_shortcut_confirm_key();
 IF has_function_privilege('anon','public.shortcut_cancel_sms_reply(text,text)','EXECUTE')
 OR has_table_privilege('anon','public.shortcut_cancel_notice','SELECT') THEN RAISE EXCEPTION 'Notification data exposed'; END IF;
 -- Valid cancellation, and boundary cases: 61 minutes vs 59 minutes, settled and paid.
 FOR i IN 1..4 LOOP
  future:=(clock_timestamp() AT TIME ZONE 'Asia/Tokyo')+make_interval(mins=>CASE WHEN i=2 THEN 59 ELSE 61 END);
  INSERT INTO public.reservations(therapist_id,work_date,start_time,end_time,status,customer_phone,course_minutes,total_amount,oil_type,price_finalized_at)
  VALUES('cast',future::date,future::time,(future+interval '60 minutes')::time,'confirmed','09000000000',60,16000,'normal',CASE WHEN i=3 THEN clock_timestamp() ELSE NULL END) RETURNING id INTO rid;
  token:=replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-','');
  hash:=sha256(convert_to(token,'UTF8'));
  INSERT INTO public.customer_booking_access(reservation_id,token_hash,expires_at) VALUES(rid::text,hash,clock_timestamp()+interval '1 day');
  IF i=4 THEN INSERT INTO public.reward_records VALUES(rid); END IF;
  before_result:=public.customer_booking_summary(token);
  IF i=1 THEN
   IF before_result->>'can_request_cancel'<>'true' THEN RAISE EXCEPTION 'Allowed action missing'; END IF;
   result:=public.customer_request_booking_cancellation(token);
   IF result->>'status'<>'cancelled' OR result->>'cancellation_state'<>'approved' OR EXISTS(SELECT 1 FROM public.reservations WHERE id=rid) THEN RAISE EXCEPTION 'Cancellation did not release slot'; END IF;
   IF public.customer_booking_summary(token)->>'status'<>'cancelled' THEN RAISE EXCEPTION 'Cancelled status lost'; END IF;
   code:=result->>'notice_code';
   IF code IS NULL OR code !~ '^[0-9a-f]{32}$' THEN RAISE EXCEPTION 'Notice missing'; END IF;
   IF public.customer_request_booking_cancellation(token) ? 'notice_code' THEN RAISE EXCEPTION 'Repeated notice generated'; END IF;
   msg:='【MOONone キャンセル完了通知】'||E'\n通知コード：'||code;
   IF public.shortcut_confirm_received_sms(key,'08000000000',msg)->>'status'<>'manual_required' THEN RAISE EXCEPTION 'Wrong sender accepted'; END IF;
   result:=public.shortcut_confirm_received_sms(key,'+819000000000',msg);
   IF result->>'status'<>'cancelled' OR result->>'recipient'<>'09000000000' OR result->>'should_send'<>'true' OR position('キャンセル完了' IN result->>'reply_body')=0 THEN RAISE EXCEPTION 'Reply invalid'; END IF;
   result:=public.shortcut_confirm_received_sms(key,'09000000000',msg);
   IF result->>'status'<>'already_processed' OR result ? 'reply_body' THEN RAISE EXCEPTION 'Repeated reply'; END IF;
  ELSE
   IF before_result->>'can_request_cancel'<>'false' THEN RAISE EXCEPTION 'UI eligibility wrong: %',i; END IF;
   BEGIN
    PERFORM public.customer_request_booking_cancellation(token);
    RAISE EXCEPTION 'Ineligible cancellation accepted' USING ERRCODE='XX000';
   EXCEPTION WHEN raise_exception THEN NULL; END;
   IF NOT EXISTS(SELECT 1 FROM public.reservations WHERE id=rid) THEN RAISE EXCEPTION 'Ineligible reservation removed'; END IF;
  END IF;
 END LOOP;
 BEGIN
  PERFORM public.customer_request_booking_cancellation(repeat('0',64));
  RAISE EXCEPTION 'Invalid token accepted' USING ERRCODE='XX000';
 EXCEPTION WHEN raise_exception THEN NULL; END;
 RAISE NOTICE 'Cancellation cutoff, private token, availability, settled/paid protection, SMS sender and one-time reply PASS';
END
$test$;
ROLLBACK;
