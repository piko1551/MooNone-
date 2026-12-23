\set ON_ERROR_STOP on
BEGIN;
DO $test$
DECLARE key text; old_key text; ref jsonb; code text; mid text; msg text; d date:=(clock_timestamp() AT TIME ZONE 'Asia/Tokyo')::date+2; result jsonb; row_data public.reservations%ROWTYPE; token text; replay jsonb;
BEGIN
 IF has_function_privilege('anon','public.admin_rotate_shortcut_confirm_key()','EXECUTE')
 OR has_table_privilege('authenticated','public.shortcut_confirm_key','SELECT') OR has_table_privilege('anon','public.shortcut_confirm_hold','SELECT')
 THEN RAISE EXCEPTION 'Privilege leak'; END IF;
 BEGIN
  PERFORM public.admin_rotate_shortcut_confirm_key();
  RAISE EXCEPTION 'Admin check bypass' USING ERRCODE='XX000';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 ref:=public.create_shortcut_coupon_hold('cast',d,'12:00',60,14000,'本指名',2000,'ノーマルオイル',0,16000,null);
 IF ref ? 'shortcut_code' THEN RAISE EXCEPTION 'Default should be disabled'; END IF;
 DELETE FROM public.reservations;
 PERFORM set_config('test.is_admin','yes',true);
 old_key:=public.admin_rotate_shortcut_confirm_key();
 key:=public.admin_rotate_shortcut_confirm_key();
 ref:=public.create_shortcut_coupon_hold('cast',d,'12:00',60,14000,'本指名',2000,'ノーマルオイル',0,16000,null);
 code:=ref->>'shortcut_code'; mid:=ref->>'id';
 msg:='【MOONone 予約希望】'||E'\n\n'||'お名前（ニックネーム可）：Synthetic'||E'\n\n'||'予約確認コード：'||code||E'\n'||'合計料金：1円';
 BEGIN
  PERFORM public.shortcut_confirm_received_sms(old_key,'09000000000',msg);
  RAISE EXCEPTION 'Rotated key accepted' USING ERRCODE='XX000';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 IF public.shortcut_confirm_received_sms(key,'Unknown Contact',msg)->>'status'<>'manual_required' THEN RAISE EXCEPTION 'Sender validation failed'; END IF;
 IF public.shortcut_confirm_received_sms(key,'09000000000',replace(msg,code,repeat('0',32)))->>'status'<>'manual_required' THEN RAISE EXCEPTION 'Invalid code accepted'; END IF;
 IF public.shortcut_confirm_received_sms(key,'09000000000',msg||E'\n予約確認コード：'||code)->>'status'<>'manual_required' THEN RAISE EXCEPTION 'Duplicate code accepted'; END IF;
 IF public.shortcut_confirm_received_sms(key,'09000000000',replace(msg,'Synthetic',''))->>'status'<>'manual_required' THEN RAISE EXCEPTION 'Missing name accepted'; END IF;
 UPDATE public.reservations SET discount_amount=1000 WHERE id::text=mid;
 result:=public.shortcut_confirm_received_sms(device_key=>key,sender=>'+819000000000',message=>msg);
 IF result->>'status'<>'confirmed' THEN RAISE EXCEPTION 'Valid hold failed: %',result; END IF;
 SELECT * INTO row_data FROM public.reservations WHERE id::text=mid;
 IF row_data.customer_phone<>'09000000000' OR row_data.customer_name<>'Synthetic' OR row_data.total_amount<>16000 OR row_data.status<>'confirmed' OR row_data.hold_expires_at IS NOT NULL THEN RAISE EXCEPTION 'Stored reservation invalid'; END IF;
 IF result->>'recipient'<>'09000000000' OR result->>'should_send'<>'true'
 OR position('合計：15000円' IN result->>'reply_body')=0 OR position('合計：1円' IN result->>'reply_body')>0
 OR position('Synthetic Cast' IN result->>'reply_body')=0 THEN RAISE EXCEPTION 'Reply details invalid'; END IF;
 token:=substring(result->>'reply_body' FROM '#token=([0-9a-f]{64})');
 IF token IS NULL OR NOT EXISTS(SELECT 1 FROM public.customer_booking_access WHERE reservation_id=mid AND token_hash=sha256(convert_to(token,'UTF8')))
 OR has_table_privilege('anon','public.customer_booking_access','SELECT') THEN RAISE EXCEPTION 'Private link invalid'; END IF;
 replay:=public.shortcut_confirm_received_sms(key,'08000000000',msg);
 IF replay->>'status'<>'already_processed' OR replay ? 'reply_body' OR replay ? 'recipient' OR replay ? 'should_send' THEN RAISE EXCEPTION 'Duplicate reply not blocked'; END IF;
 ref:=public.create_shortcut_coupon_hold('cast',d,'12:30',60,14000,'本指名',2000,'ノーマルオイル',0,16000,null);
 msg:=replace(msg,code,ref->>'shortcut_code');
 IF public.shortcut_confirm_received_sms(key,'09000000000',msg)->>'status'<>'manual_required' THEN RAISE EXCEPTION 'Overlap accepted'; END IF;
 code:=ref->>'shortcut_code';
 ref:=public.create_shortcut_coupon_hold('cast',d,'17:00',60,14000,'本指名',2000,'ノーマルオイル',0,16000,null);
 msg:=replace(msg,code,ref->>'shortcut_code');
 UPDATE public.reservations SET hold_expires_at=clock_timestamp()-interval '1 second' WHERE id::text=ref->>'id';
 IF public.shortcut_confirm_received_sms(key,'09000000000',msg)->>'status'<>'manual_required' THEN RAISE EXCEPTION 'Expired hold accepted'; END IF;
 PERFORM public.admin_disable_shortcut_confirm();
 BEGIN
  PERFORM public.shortcut_confirm_received_sms(key,'09000000000',msg);
  RAISE EXCEPTION 'Disabled key accepted' USING ERRCODE='XX000';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 RAISE NOTICE 'Shortcut SMS confirmation: default disabled, admin permission, key rotation, valid sender, exact code, replay, overlap, expiration, authoritative pricing, private link, reply recipient, replay suppression PASS';
END
$test$;
ROLLBACK;
