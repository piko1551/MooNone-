-- Stage only: keep existing admin-review route accessible for legacy requests.
BEGIN;
CREATE OR REPLACE FUNCTION public.customer_request_booking_cancellation(p_token text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE a public.customer_booking_access%ROWTYPE; b public.reservations%ROWTYPE;
 cast_id text; at_time timestamptz; begins timestamptz; code text; phone text;
BEGIN
 IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'Booking link unavailable'; END IF;
 SELECT * INTO a FROM public.customer_booking_access WHERE token_hash=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp() FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Booking link unavailable'; END IF;
 IF a.cancellation_state='approved' THEN RETURN jsonb_build_object('status','cancelled','cancellation_state','approved'); END IF;
 SELECT therapist_id::text INTO cast_id FROM public.reservations WHERE id::text=a.reservation_id;
 IF NOT FOUND THEN RAISE EXCEPTION 'Booking unavailable'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended(cast_id,0));
 SELECT * INTO b FROM public.reservations WHERE id::text=a.reservation_id FOR UPDATE;
 at_time:=clock_timestamp();
 IF NOT FOUND OR b.therapist_id::text IS DISTINCT FROM cast_id OR b.status IS DISTINCT FROM 'confirmed'
 OR b.price_finalized_at IS NOT NULL OR a.expires_at<=at_time
 OR EXISTS(SELECT 1 FROM public.reward_records rr WHERE rr.reservation_id::text=a.reservation_id)
 OR EXISTS(SELECT 1 FROM public.store_sales ss WHERE ss.reservation_id::text=a.reservation_id)
 THEN RAISE EXCEPTION 'Booking unavailable'; END IF;
 begins:=(b.work_date+coalesce(b.start_day_offset,0)+b.start_time::time) AT TIME ZONE 'Asia/Tokyo';
 IF begins IS NULL OR begins<at_time+interval '1 hour' THEN RAISE EXCEPTION 'Cancellation deadline passed'; END IF;
 -- Follow the existing approved admin path: remove the live reservation; keep approved access state.
 DELETE FROM public.reservations WHERE id=b.id;
 UPDATE public.customer_booking_access SET cancellation_state='approved',cancellation_requested_at=coalesce(cancellation_requested_at,at_time),cancellation_reviewed_at=at_time
 WHERE reservation_id=a.reservation_id;
 -- Only issue a notice when the shop device is enabled and the saved sender number is usable.
 phone:=regexp_replace(coalesce(b.customer_phone,''),'[^0-9]','','g');
 IF phone ~ '^81[789]0[0-9]{8}$' THEN phone:='0'||substring(phone,3); END IF;
 IF phone ~ '^0[789]0[0-9]{8}$' AND EXISTS(SELECT 1 FROM public.shortcut_confirm_key WHERE singleton) THEN
   code:=replace(gen_random_uuid()::text,'-','');
   INSERT INTO public.shortcut_cancel_notice(code_hash,reservation_id,phone,expires_at)
   VALUES(sha256(convert_to(code,'UTF8')),a.reservation_id,phone,at_time+interval '1 day');
   RETURN jsonb_build_object('status','cancelled','cancellation_state','approved','notice_code',code);
 END IF;
 RETURN jsonb_build_object('status','cancelled','cancellation_state','approved');
END
$fn$;
REVOKE ALL ON FUNCTION public.customer_request_booking_cancellation(text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.customer_request_booking_cancellation(text) TO anon,authenticated;
COMMIT;
BEGIN;
CREATE OR REPLACE FUNCTION public.customer_booking_summary(p_token text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $fn$
DECLARE
  access_row public.customer_booking_access%ROWTYPE;
  booking public.reservations%ROWTYPE;
  begins_at timestamptz;
  cast_name text;
BEGIN
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN
    RAISE EXCEPTION 'Booking link unavailable';
  END IF;
  SELECT * INTO access_row FROM public.customer_booking_access
    WHERE token_hash=sha256(convert_to(p_token,'UTF8')) AND expires_at>statement_timestamp();
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking link unavailable'; END IF;
  IF access_row.cancellation_state='approved' THEN
    RETURN jsonb_build_object('status','cancelled','can_change',false,'can_request_cancel',false);
  END IF;
  SELECT * INTO booking FROM public.reservations WHERE id::text=access_row.reservation_id;
  IF NOT FOUND OR booking.status <> 'confirmed' THEN RAISE EXCEPTION 'Booking link unavailable'; END IF;
  begins_at := (booking.work_date+COALESCE(booking.start_day_offset,0)+booking.start_time::time)
                AT TIME ZONE 'Asia/Tokyo';
  SELECT name INTO cast_name FROM public.therapists WHERE id=booking.therapist_id;
  RETURN jsonb_build_object(
    'status',booking.status,'cancellation_state',access_row.cancellation_state,
    'therapist_name',cast_name,'work_date',booking.work_date,
    'start_time',booking.start_time,'end_time',booking.end_time,
    'start_day_offset',COALESCE(booking.start_day_offset,0),
    'end_day_offset',COALESCE(booking.end_day_offset,0),
    'course_minutes',booking.course_minutes,'oil_type',booking.oil_type,
    'total_amount',booking.total_amount,'discount_amount',COALESCE(booking.discount_amount,0),
    'can_change',public.staged_customer_change_eligible(booking,access_row,statement_timestamp()),
    'can_request_cancel',begins_at>=statement_timestamp()+interval '1 hour'
      AND booking.price_finalized_at IS NULL AND access_row.cancellation_state IN ('none','rejected') AND NOT EXISTS(SELECT 1 FROM public.reward_records rr WHERE rr.reservation_id::text=booking.id::text) AND NOT EXISTS(SELECT 1 FROM public.store_sales ss WHERE ss.reservation_id::text=booking.id::text)
  );
END
$fn$;
REVOKE ALL ON FUNCTION public.customer_booking_summary(text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.customer_booking_summary(text) TO anon,authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
