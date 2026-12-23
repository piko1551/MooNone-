-- Staging candidate only. Never run against production until iPhone sender/input test succeeds.
BEGIN;
CREATE TABLE public.shortcut_confirm_key(singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton), key_hash bytea NOT NULL);
CREATE TABLE public.shortcut_confirm_hold(code_hash bytea PRIMARY KEY, reservation_id text UNIQUE NOT NULL, consumed_at timestamptz);
ALTER TABLE public.shortcut_confirm_key ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.shortcut_confirm_hold ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.shortcut_confirm_key, public.shortcut_confirm_hold FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.admin_rotate_shortcut_confirm_key() RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE secret text;
BEGIN
 IF public.is_admin() IS NOT TRUE THEN RAISE EXCEPTION 'Administrator required' USING ERRCODE='42501'; END IF;
 secret:=replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-','');
 INSERT INTO public.shortcut_confirm_key(singleton,key_hash) VALUES(true,sha256(convert_to(secret,'UTF8')))
 ON CONFLICT(singleton) DO UPDATE SET key_hash=EXCLUDED.key_hash;
 RETURN secret;
END
$fn$;
CREATE FUNCTION public.admin_disable_shortcut_confirm() RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
BEGIN
 IF public.is_admin() IS NOT TRUE THEN RAISE EXCEPTION 'Administrator required' USING ERRCODE='42501'; END IF;
 DELETE FROM public.shortcut_confirm_key;
END
$fn$;

CREATE FUNCTION public.create_shortcut_coupon_hold(
p_therapist_id text,p_work_date date,p_start_time time,p_course_minutes integer,p_course_amount integer,p_nomination_type text,p_nomination_fee integer,p_oil_type text,p_oil_fee integer,p_total_amount integer,p_coupon_id text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE saved jsonb; code text;
BEGIN
 saved:=public.create_coupon_hold(p_therapist_id,p_work_date,p_start_time,p_course_minutes,p_course_amount,p_nomination_type,p_nomination_fee,p_oil_type,p_oil_fee,p_total_amount,p_coupon_id);
 IF NOT EXISTS(SELECT 1 FROM public.shortcut_confirm_key WHERE singleton) THEN RETURN saved; END IF;
 code:=replace(gen_random_uuid()::text,'-','');
 INSERT INTO public.shortcut_confirm_hold(code_hash,reservation_id) VALUES(sha256(convert_to(code,'UTF8')),saved->>'id');
 RETURN saved||jsonb_build_object('shortcut_code',code);
END
$fn$;

-- Isolated notification handoff: customer site completes cancellation, then optionally
-- sends the generated notice SMS to the shop. No external SMS API is used.
CREATE TABLE public.shortcut_cancel_notice (
 code_hash bytea PRIMARY KEY, reservation_id text UNIQUE NOT NULL, phone text NOT NULL,
 expires_at timestamptz NOT NULL, consumed_at timestamptz
);
ALTER TABLE public.shortcut_cancel_notice ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.shortcut_cancel_notice FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION public.shortcut_cancel_sms_reply(phone_arg text,body_arg text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE n public.shortcut_cancel_notice%ROWTYPE; code text; codes integer;
BEGIN
 SELECT count(*),min(btrim(substring(line,length('通知コード：')+1))) INTO codes,code
 FROM unnest(string_to_array(body_arg,E'\n')) AS line WHERE starts_with(line,'通知コード：');
 IF codes<>1 OR code IS NULL OR code !~ '^[0-9a-f]{32}$' THEN RETURN jsonb_build_object('status','manual_required'); END IF;
 SELECT * INTO n FROM public.shortcut_cancel_notice WHERE code_hash=sha256(convert_to(code,'UTF8')) FOR UPDATE;
 IF NOT FOUND OR n.phone IS DISTINCT FROM phone_arg OR n.expires_at<=clock_timestamp() THEN RETURN jsonb_build_object('status','manual_required'); END IF;
 IF n.consumed_at IS NOT NULL THEN RETURN jsonb_build_object('status','already_processed'); END IF;
 IF NOT EXISTS(SELECT 1 FROM public.customer_booking_access a WHERE a.reservation_id=n.reservation_id AND a.cancellation_state='approved')
 THEN RETURN jsonb_build_object('status','manual_required'); END IF;
 UPDATE public.shortcut_cancel_notice SET consumed_at=clock_timestamp() WHERE code_hash=n.code_hash;
 RETURN jsonb_build_object('status','cancelled','should_send',true,'recipient',n.phone,
 'reply_body','【MOONone キャンセル完了】'||E'\n'||'ご予約のキャンセルが完了しました。またのご利用をお待ちしております。');
END
$fn$;
REVOKE ALL ON FUNCTION public.shortcut_cancel_sms_reply(text,text) FROM PUBLIC,anon,authenticated,service_role;

CREATE TABLE public.shortcut_change_notice (
 code_hash bytea PRIMARY KEY, reservation_id text UNIQUE NOT NULL, phone text NOT NULL,
 changed_at timestamptz NOT NULL, work_date date NOT NULL, start_minute integer NOT NULL, expires_at timestamptz NOT NULL, consumed_at timestamptz
);
ALTER TABLE public.shortcut_change_notice ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.shortcut_change_notice FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION public.shortcut_change_sms_reply(phone_arg text,body_arg text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE n public.shortcut_change_notice%ROWTYPE; a public.customer_booking_access%ROWTYPE;
 b public.reservations%ROWTYPE; code text; codes integer; rid text; date_label text; phone text;
BEGIN
 SELECT count(*),min(btrim(substring(line,length('通知コード：')+1))) INTO codes,code
 FROM unnest(string_to_array(body_arg,E'\n')) AS line WHERE starts_with(line,'通知コード：');
 IF codes<>1 OR code IS NULL OR code !~ '^[0-9a-f]{32}$' THEN RETURN jsonb_build_object('status','manual_required'); END IF;
 SELECT reservation_id INTO rid FROM public.shortcut_change_notice WHERE code_hash=sha256(convert_to(code,'UTF8'));
 IF NOT FOUND THEN RETURN jsonb_build_object('status','manual_required'); END IF;
 -- Acquire the same access-row lock order as customer change/cancellation.
 SELECT * INTO a FROM public.customer_booking_access WHERE reservation_id=rid FOR UPDATE;
 IF NOT FOUND OR a.cancellation_state NOT IN ('none','rejected') THEN RETURN jsonb_build_object('status','manual_required'); END IF;
 SELECT * INTO n FROM public.shortcut_change_notice WHERE code_hash=sha256(convert_to(code,'UTF8')) FOR UPDATE;
 IF NOT FOUND OR n.phone IS DISTINCT FROM phone_arg OR n.expires_at<=clock_timestamp() OR n.changed_at IS DISTINCT FROM a.last_changed_at THEN RETURN jsonb_build_object('status','manual_required'); END IF;
 IF n.consumed_at IS NOT NULL THEN RETURN jsonb_build_object('status','already_processed'); END IF;
 SELECT * INTO b FROM public.reservations WHERE id::text=rid;
 IF NOT FOUND OR b.status IS DISTINCT FROM 'confirmed' OR b.work_date IS DISTINCT FROM n.work_date
 OR (coalesce(b.start_day_offset,0)*1440+extract(epoch FROM b.start_time::time)::integer/60) IS DISTINCT FROM n.start_minute
 THEN RETURN jsonb_build_object('status','manual_required'); END IF;
 phone:=regexp_replace(coalesce(b.customer_phone,''),'[^0-9]','','g');
 IF phone ~ '^81[789]0[0-9]{8}$' THEN phone:='0'||substring(phone,3); END IF;
 IF phone IS DISTINCT FROM n.phone THEN RETURN jsonb_build_object('status','manual_required'); END IF;
 date_label:=to_char(b.work_date+coalesce(b.start_day_offset,0)+b.start_time::time,'YYYY/MM/DD HH24:MI');
 UPDATE public.shortcut_change_notice SET consumed_at=clock_timestamp() WHERE code_hash=n.code_hash;
 RETURN jsonb_build_object('status','changed','should_send',true,'recipient',n.phone,
 'reply_body','【MOONone 予約変更完了】'||E'\n'||'変更後：'||date_label||E'\n'||'ご予約日時の変更が完了しました。');
END
$fn$;
REVOKE ALL ON FUNCTION public.shortcut_change_sms_reply(text,text) FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.shortcut_confirm_received_sms(device_key text,sender text,message text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE p_device_key ALIAS FOR $1; p_sender ALIAS FOR $2; p_body ALIAS FOR $3;
 phone text; customer text; code text; names integer; codes integer; h public.shortcut_confirm_hold%ROWTYPE;
 r public.reservations%ROWTYPE; cast_id text; begins timestamp; ends timestamp; body text;
 token text; cast_name text; reply_body text; begins_at timestamptz;
BEGIN
 IF p_device_key IS NULL OR p_device_key !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'Unauthorized' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.shortcut_confirm_key WHERE singleton AND key_hash=sha256(convert_to(p_device_key,'UTF8')) FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Unauthorized' USING ERRCODE='42501'; END IF;
 IF p_sender IS NULL OR length(p_sender)>32 OR p_sender !~ '^\+?[0-9 ()-]+$' OR p_body IS NULL OR length(p_body)>4000
 THEN RETURN jsonb_build_object('status','manual_required'); END IF;
 phone:=regexp_replace(p_sender,'[^0-9]','','g');
 IF phone ~ '^81[789]0[0-9]{8}$' THEN phone:='0'||substring(phone,3); END IF;
 IF phone !~ '^0[789]0[0-9]{8}$' THEN RETURN jsonb_build_object('status','manual_required'); END IF;
 body:=replace(p_body,E'\r\n',E'\n');
 IF split_part(body,E'\n',1)='【MOONone 日時変更完了通知】' THEN RETURN public.shortcut_change_sms_reply(phone,body); END IF;
 IF split_part(body,E'\n',1)='【MOONone キャンセル完了通知】' THEN RETURN public.shortcut_cancel_sms_reply(phone,body); END IF;
 IF split_part(body,E'\n',1)<>'【MOONone 予約希望】' THEN RETURN jsonb_build_object('status','manual_required'); END IF;
 SELECT count(*),min(btrim(substring(line,length('お名前（ニックネーム可）：')+1))) INTO names,customer
 FROM unnest(string_to_array(body,E'\n')) AS line WHERE starts_with(line,'お名前（ニックネーム可）：');
 SELECT count(*),min(btrim(substring(line,length('予約確認コード：')+1))) INTO codes,code
 FROM unnest(string_to_array(body,E'\n')) AS line WHERE starts_with(line,'予約確認コード：');
 IF names<>1 OR codes<>1 OR customer IS NULL OR length(customer) NOT BETWEEN 1 AND 80 OR customer ~ '[[:cntrl:]]'
 OR code IS NULL OR code !~ '^[0-9a-f]{32}$' THEN RETURN jsonb_build_object('status','manual_required'); END IF;
 SELECT * INTO h FROM public.shortcut_confirm_hold WHERE code_hash=sha256(convert_to(code,'UTF8'));
 IF NOT FOUND THEN RETURN jsonb_build_object('status','manual_required'); END IF;
 SELECT therapist_id::text INTO cast_id FROM public.reservations WHERE id::text=h.reservation_id;
 IF cast_id IS NULL THEN RETURN jsonb_build_object('status','manual_required'); END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended(cast_id,0));
 SELECT * INTO h FROM public.shortcut_confirm_hold WHERE code_hash=sha256(convert_to(code,'UTF8')) FOR UPDATE;
 IF h.consumed_at IS NOT NULL THEN RETURN jsonb_build_object('status','already_processed'); END IF;
 SELECT * INTO r FROM public.reservations WHERE id::text=h.reservation_id FOR UPDATE;
 IF NOT FOUND OR r.therapist_id::text<>cast_id OR r.status<>'hold' OR r.hold_expires_at IS NULL OR r.hold_expires_at<=clock_timestamp()
 OR r.price_finalized_at IS NOT NULL
 OR EXISTS(SELECT 1 FROM public.customer_booking_access a WHERE a.reservation_id=h.reservation_id) THEN RETURN jsonb_build_object('status','manual_required'); END IF;
 begins:=r.work_date+coalesce(r.start_day_offset,0)+r.start_time::time;
 ends:=r.work_date+coalesce(r.end_day_offset,0)+r.end_time::time;
 IF begins<=clock_timestamp() AT TIME ZONE 'Asia/Tokyo' OR ends<=begins
 OR NOT EXISTS(SELECT 1 FROM public.schedule s JOIN public.therapists t ON t.id=s.therapist_id
 WHERE s.therapist_id=cast_id AND s.work_date=r.work_date AND t.active
 AND s.work_date+s.start_time::time<=begins
 AND s.work_date+s.end_time::time+CASE WHEN s.end_time::time<=s.start_time::time THEN interval '1 day' ELSE interval '0' END>=ends)
 OR EXISTS(SELECT 1 FROM public.reservations x WHERE x.therapist_id::text=cast_id AND x.id<>r.id
 AND x.work_date BETWEEN r.work_date-1 AND r.work_date+1
 AND (x.status='confirmed' OR (x.status='hold' AND x.hold_expires_at>clock_timestamp()))
 AND x.work_date+coalesce(x.start_day_offset,0)+x.start_time::time<ends+interval '15 minutes'
 AND x.work_date+coalesce(x.end_day_offset,0)+x.end_time::time>begins-interval '15 minutes')
 THEN RETURN jsonb_build_object('status','manual_required'); END IF;
 -- Existing triggers keep server-side coupon/price rules authoritative. No amount or date is read from SMS.
 UPDATE public.reservations SET status='confirmed',customer_name=customer,customer_phone=phone,hold_expires_at=NULL WHERE id=r.id AND status='hold' RETURNING * INTO r;
 IF NOT FOUND THEN RETURN jsonb_build_object('status','manual_required'); END IF;
 -- Issue a one-time customer link in the same transaction as confirmation.
 -- Never replace a pre-existing link or persist the plaintext token/SMS.
 token:=replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-','');
 begins_at:=begins AT TIME ZONE 'Asia/Tokyo';
 INSERT INTO public.customer_booking_access(reservation_id,token_hash,expires_at)
 VALUES(h.reservation_id,sha256(convert_to(token,'UTF8')),begins_at+interval '1 day');
 SELECT name INTO STRICT cast_name FROM public.therapists WHERE id=r.therapist_id;
 IF r.total_amount IS NULL OR r.total_amount-coalesce(r.discount_amount,0)<0 OR cast_name IS NULL THEN
   RAISE EXCEPTION 'Confirmation details unavailable';
 END IF;
 reply_body:='【MOONone 予約確定】'||E'\n'
   ||to_char(begins,'YYYY/MM/DD HH24:MI')||'〜'||to_char(ends,'YYYY/MM/DD HH24:MI')||E'\n'
   ||'担当：'||cast_name||E'\n'
   ||'コース：'||r.course_minutes||'分'||E'\n'
   ||'合計：'||(r.total_amount-coalesce(r.discount_amount,0))||'円'||E'\n'
   ||'ご予約確認・変更・キャンセル（ご本人専用）：'||E'\n'
   ||'https://piko1551.github.io/MooNone-/customer-booking.html#token='||token||E'\n'
   ||'※専用URLは他の方に共有しないでください。';
 UPDATE public.shortcut_confirm_hold SET consumed_at=clock_timestamp() WHERE reservation_id=h.reservation_id;
 RETURN jsonb_build_object('status','confirmed','should_send',true,'recipient',phone,'reply_body',reply_body);
END
$fn$;
REVOKE ALL ON FUNCTION public.admin_rotate_shortcut_confirm_key(),public.admin_disable_shortcut_confirm() FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.admin_rotate_shortcut_confirm_key(),public.admin_disable_shortcut_confirm() TO authenticated;
REVOKE ALL ON FUNCTION public.create_shortcut_coupon_hold(text,date,time,integer,integer,text,integer,text,integer,integer,text),public.shortcut_confirm_received_sms(text,text,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.create_shortcut_coupon_hold(text,date,time,integer,integer,text,integer,text,integer,integer,text),public.shortcut_confirm_received_sms(text,text,text) TO anon,authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
