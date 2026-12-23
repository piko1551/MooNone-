\set ON_ERROR_STOP on
BEGIN;
DO $test$
DECLARE key text; token text; old_code text; code text; msg text; result jsonb; rid uuid; other uuid;
 d date:=(clock_timestamp() AT TIME ZONE 'Asia/Tokyo')::date+2; t timestamp; near_start timestamp; near_min int;
BEGIN
 PERFORM set_config('test.is_admin','yes',true);
 key:=public.admin_rotate_shortcut_confirm_key();
 IF has_function_privilege('anon','public.shortcut_change_sms_reply(text,text)','EXECUTE') OR has_table_privilege('anon','public.shortcut_change_notice','SELECT') THEN RAISE EXCEPTION 'Notice privileges leaked'; END IF;
 INSERT INTO public.reservations(therapist_id,work_date,start_time,end_time,status,customer_phone,course_minutes,total_amount,oil_type)
 VALUES('cast',d,'12:00','13:00','confirmed','09000000000',60,16000,'normal') RETURNING id INTO rid;
 INSERT INTO public.reservations(therapist_id,work_date,start_time,end_time,status,customer_phone,course_minutes,total_amount)
 VALUES('cast',d,'16:00','17:00','confirmed','08000000000',60,16000) RETURNING id INTO other;
 token:=replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-','');
 INSERT INTO public.customer_booking_access(reservation_id,token_hash,expires_at) VALUES(rid::text,sha256(convert_to(token,'UTF8')),clock_timestamp()+interval '4 days');
 IF public.customer_booking_summary(token)->>'can_change'<>'true' THEN RAISE EXCEPTION 'Change eligibility failed'; END IF;
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(public.customer_booking_change_slots(token)) x WHERE x->>'work_date'=d::text AND x->>'start_minute'='840') THEN RAISE EXCEPTION 'Valid slot missing'; END IF;
 BEGIN
  PERFORM public.customer_change_booking(token,d,960);
  RAISE EXCEPTION 'Overlap accepted' USING ERRCODE='XX000';
 EXCEPTION WHEN raise_exception THEN NULL; END;
 IF (SELECT start_time::time FROM public.reservations WHERE id=rid)<>'12:00'::time THEN RAISE EXCEPTION 'Original slot lost'; END IF;
 result:=public.customer_change_booking(token,d,840);
 old_code:=result->>'notice_code';
 IF old_code IS NULL OR (SELECT start_time::time FROM public.reservations WHERE id=rid)<>'14:00'::time THEN RAISE EXCEPTION 'Move failed'; END IF;
 result:=public.customer_change_booking(token,d,1080);
 code:=result->>'notice_code';
 IF code IS NULL OR old_code=code OR (SELECT start_time::time FROM public.reservations WHERE id=rid)<>'18:00'::time THEN RAISE EXCEPTION 'Second move failed'; END IF;
 IF public.shortcut_confirm_received_sms(key,'09000000000','【MOONone 日時変更完了通知】'||E'\n通知コード：'||old_code)->>'status'<>'manual_required' THEN RAISE EXCEPTION 'Stale reply allowed'; END IF;
 msg:='【MOONone 日時変更完了通知】'||E'\n通知コード：'||code;
 IF public.shortcut_confirm_received_sms(key,'08000000000',msg)->>'status'<>'manual_required' THEN RAISE EXCEPTION 'Different sender accepted'; END IF;
 result:=public.shortcut_confirm_received_sms(key,'+819000000000',msg);
 IF result->>'status'<>'changed' OR result->>'should_send'<>'true' OR result->>'recipient'<>'09000000000' OR position('18:00' IN result->>'reply_body')=0 THEN RAISE EXCEPTION 'Incorrect change reply'; END IF;
 result:=public.shortcut_confirm_received_sms(key,'09000000000',msg);
 IF result->>'status'<>'already_processed' OR result ? 'reply_body' THEN RAISE EXCEPTION 'Duplicate reply'; END IF;
 -- Test source cutoff and target cutoff independently using a dynamic Japan-time fixture.
 t:=clock_timestamp() AT TIME ZONE 'Asia/Tokyo';
 near_start:=date_trunc('hour',t)+interval '45 minutes';
 IF near_start<=t THEN near_start:=near_start+interval '30 minutes'; END IF;
 near_min:=extract(hour FROM near_start)::int*60+extract(minute FROM near_start)::int;
 INSERT INTO public.schedule(therapist_id,work_date,start_time,end_time) VALUES('cast',near_start::date,'00:00','00:00');
 BEGIN
  PERFORM public.customer_change_booking(token,near_start::date,near_min);
  RAISE EXCEPTION 'Target under 1 hour accepted' USING ERRCODE='XX000';
 EXCEPTION WHEN raise_exception THEN NULL; END;
 UPDATE public.reservations SET work_date=near_start::date,start_day_offset=0,start_time=near_start::time,end_time=(near_start+interval '1 hour')::time WHERE id=rid;
 IF public.customer_booking_summary(token)->>'can_change'<>'false' THEN RAISE EXCEPTION 'Source cutoff displayed wrong'; END IF;
 BEGIN
  PERFORM public.customer_change_booking(token,d,840);
  RAISE EXCEPTION 'Source under 1 hour accepted' USING ERRCODE='XX000';
 EXCEPTION WHEN raise_exception THEN NULL; END;
 -- A separate unexpired booking within 24h but over 1h must be eligible.
 t:=(clock_timestamp() AT TIME ZONE 'Asia/Tokyo')+interval '2 hours';
 UPDATE public.reservations SET work_date=t::date,start_day_offset=0,start_time=t::time,end_time=(t+interval '1 hour')::time WHERE id=rid;
 IF public.customer_booking_summary(token)->>'can_change'<>'true' THEN RAISE EXCEPTION 'Old 24h cutoff still active'; END IF;
 RAISE NOTICE 'Date change: 1-hour eligibility, slot overlap, old slot preservation, latest notice, sender and one-time reply PASS';
END
$test$;
ROLLBACK;
