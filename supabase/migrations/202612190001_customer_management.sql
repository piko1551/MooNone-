-- MOONone: atomic customer-management schema migration. 
-- No changes to existing reservation rows; new objects only, including replacement of a function created in this transaction.
-- Rehearse in an isolated database before any production use. Do not rerun after success.
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '60s';

DO $preflight$
BEGIN
  IF to_regclass('public.customer_booking_access') IS NOT NULL
    OR EXISTS (SELECT 1 FROM pg_proc WHERE pronamespace='public'::regnamespace
      AND proname IN ('admin_issue_customer_booking_link','admin_list_customer_cancellation_requests','admin_review_customer_cancellation','customer_booking_summary','customer_request_booking_cancellation','customer_booking_change_slots','customer_change_booking','staged_customer_change_eligible','staged_customer_slot_available')) THEN
    RAISE EXCEPTION 'Customer management objects already exist; stop for review';
  END IF;
  IF to_regclass('public.reservations') IS NULL OR to_regclass('public.schedule') IS NULL
     OR to_regclass('public.therapists') IS NULL OR to_regclass('public.reward_records') IS NULL
     OR to_regclass('public.store_sales') IS NULL OR to_regprocedure('public.is_admin()') IS NULL THEN
    RAISE EXCEPTION 'Required existing schema missing';
  END IF;
END
$preflight$;

CREATE TABLE public.customer_booking_access (
  reservation_id text PRIMARY KEY,
  token_hash bytea NOT NULL UNIQUE,
  expires_at timestamptz NOT NULL,
  cancellation_state text NOT NULL DEFAULT 'none'
    CHECK (cancellation_state IN ('none','pending','approved','rejected')),
  cancellation_requested_at timestamptz,
  cancellation_reviewed_at timestamptz
);
ALTER TABLE public.customer_booking_access ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.customer_booking_access FROM PUBLIC, anon, authenticated;

CREATE FUNCTION public.admin_issue_customer_booking_link(p_reservation_id text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $fn$
DECLARE
  booking public.reservations%ROWTYPE;
  token text;
  begins_at timestamptz;
BEGIN
  IF public.is_admin() IS NOT TRUE THEN
    RAISE EXCEPTION 'Administrator permission required' USING ERRCODE='42501';
  END IF;
  PERFORM 1 FROM public.customer_booking_access
    WHERE reservation_id=p_reservation_id FOR UPDATE;
  SELECT * INTO booking FROM public.reservations
    WHERE id::text=p_reservation_id FOR UPDATE;
  IF NOT FOUND OR booking.status <> 'confirmed' OR booking.price_finalized_at IS NOT NULL THEN
    RAISE EXCEPTION 'Booking unavailable';
  END IF;
  begins_at := (booking.work_date + COALESCE(booking.start_day_offset,0) + booking.start_time::time)
                AT TIME ZONE 'Asia/Tokyo';
  IF begins_at <= statement_timestamp() THEN RAISE EXCEPTION 'Booking unavailable'; END IF;
  token := replace(gen_random_uuid()::text,'-','') || replace(gen_random_uuid()::text,'-','');
  INSERT INTO public.customer_booking_access(reservation_id,token_hash,expires_at)
    VALUES(p_reservation_id,sha256(convert_to(token,'UTF8')),begins_at+interval '1 day')
  ON CONFLICT(reservation_id) DO UPDATE
    SET token_hash=EXCLUDED.token_hash,expires_at=EXCLUDED.expires_at;
  RETURN token;
END
$fn$;

CREATE FUNCTION public.customer_booking_summary(p_token text)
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
    'can_change',false,
    'can_request_cancel',begins_at>statement_timestamp()
      AND booking.price_finalized_at IS NULL AND access_row.cancellation_state IN ('none','rejected')
  );
END
$fn$;

CREATE FUNCTION public.customer_request_booking_cancellation(p_token text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $fn$
DECLARE
  access_row public.customer_booking_access%ROWTYPE;
  booking public.reservations%ROWTYPE;
  begins_at timestamptz;
BEGIN
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'Booking link unavailable'; END IF;
  SELECT * INTO access_row FROM public.customer_booking_access
    WHERE token_hash=sha256(convert_to(p_token,'UTF8'))
      AND expires_at>statement_timestamp() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking link unavailable'; END IF;
  SELECT * INTO booking FROM public.reservations WHERE id::text=access_row.reservation_id FOR UPDATE;
  IF NOT FOUND OR booking.status <> 'confirmed' OR booking.price_finalized_at IS NOT NULL THEN
    RAISE EXCEPTION 'Booking unavailable';
  END IF;
  begins_at := (booking.work_date+COALESCE(booking.start_day_offset,0)+booking.start_time::time)
                AT TIME ZONE 'Asia/Tokyo';
  IF begins_at<=statement_timestamp() THEN RAISE EXCEPTION 'Booking unavailable'; END IF;
  IF access_row.cancellation_state='approved' THEN RAISE EXCEPTION 'Booking unavailable'; END IF;
  IF access_row.cancellation_state<>'pending' THEN
    UPDATE public.customer_booking_access
      SET cancellation_state='pending',cancellation_requested_at=statement_timestamp(),
          cancellation_reviewed_at=NULL
      WHERE reservation_id=access_row.reservation_id;
  END IF;
  RETURN jsonb_build_object('cancellation_state','pending');
END
$fn$;

CREATE FUNCTION public.admin_list_customer_cancellation_requests()
RETURNS TABLE(reservation_id text,requested_at timestamptz)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $fn$
BEGIN
  IF public.is_admin() IS NOT TRUE THEN RAISE EXCEPTION 'Administrator permission required' USING ERRCODE='42501'; END IF;
  RETURN QUERY
    SELECT a.reservation_id,a.cancellation_requested_at
    FROM public.customer_booking_access a JOIN public.reservations r ON r.id::text=a.reservation_id
    WHERE a.cancellation_state='pending' AND r.status='confirmed'
    ORDER BY a.cancellation_requested_at;
END
$fn$;

CREATE FUNCTION public.admin_review_customer_cancellation(p_reservation_id text,p_approve boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $fn$
DECLARE
  access_row public.customer_booking_access%ROWTYPE;
  booking public.reservations%ROWTYPE;
  begins_at timestamptz;
  lock_therapist text;
BEGIN
  IF public.is_admin() IS NOT TRUE THEN RAISE EXCEPTION 'Administrator permission required' USING ERRCODE='42501'; END IF;
  IF p_approve IS NULL THEN RAISE EXCEPTION 'Decision required'; END IF;
  SELECT * INTO access_row FROM public.customer_booking_access
    WHERE reservation_id=p_reservation_id AND cancellation_state='pending' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Cancellation request unavailable'; END IF;
  SELECT * INTO booking FROM public.reservations WHERE id::text=p_reservation_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking unavailable'; END IF;
  lock_therapist := booking.therapist_id::text;
  PERFORM pg_advisory_xact_lock(hashtextextended(lock_therapist,0));
  SELECT * INTO booking FROM public.reservations WHERE id::text=p_reservation_id FOR UPDATE;
  IF NOT FOUND OR booking.status <> 'confirmed' OR booking.therapist_id::text IS DISTINCT FROM lock_therapist THEN RAISE EXCEPTION 'Booking unavailable or changed'; END IF;
  IF p_approve THEN
    begins_at := (booking.work_date+COALESCE(booking.start_day_offset,0)+booking.start_time::time)
                  AT TIME ZONE 'Asia/Tokyo';
    IF begins_at<=statement_timestamp() OR booking.price_finalized_at IS NOT NULL
      OR EXISTS(SELECT 1 FROM public.reward_records rr WHERE rr.reservation_id::text=p_reservation_id)
      OR EXISTS(SELECT 1 FROM public.store_sales ss WHERE ss.reservation_id::text=p_reservation_id)
      THEN RAISE EXCEPTION 'Cannot cancel completed or settled booking'; END IF;
    DELETE FROM public.reservations WHERE id::text=p_reservation_id;
  END IF;
  UPDATE public.customer_booking_access
    SET cancellation_state=CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END,
        cancellation_reviewed_at=statement_timestamp()
    WHERE reservation_id=p_reservation_id;
  RETURN jsonb_build_object('cancellation_state',CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END);
END
$fn$;

REVOKE ALL ON FUNCTION public.admin_issue_customer_booking_link(text) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.admin_list_customer_cancellation_requests() FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.admin_review_customer_cancellation(text,boolean) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.admin_issue_customer_booking_link(text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_list_customer_cancellation_requests() TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_review_customer_cancellation(text,boolean) TO authenticated;
REVOKE ALL ON FUNCTION public.customer_booking_summary(text) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.customer_request_booking_cancellation(text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.customer_booking_summary(text) TO anon,authenticated;
GRANT EXECUTE ON FUNCTION public.customer_request_booking_cancellation(text) TO anon,authenticated;

ALTER TABLE public.customer_booking_access ADD COLUMN last_changed_at timestamptz;

CREATE FUNCTION public.staged_customer_change_eligible(b public.reservations, a public.customer_booking_access, at_time timestamptz)
RETURNS boolean LANGUAGE sql STABLE SET search_path='' AS $fn$
 SELECT COALESCE(b.status='confirmed' AND b.price_finalized_at IS NULL
 AND a.cancellation_state IN ('none','rejected') AND a.expires_at>at_time
 AND ((b.work_date+COALESCE(b.start_day_offset,0)+b.start_time::time) AT TIME ZONE 'Asia/Tokyo') >= at_time+interval '24 hours'
 AND NOT EXISTS(SELECT 1 FROM public.reward_records rr WHERE rr.reservation_id::text=b.id::text)
 AND NOT EXISTS(SELECT 1 FROM public.store_sales ss WHERE ss.reservation_id::text=b.id::text),false)
$fn$;
REVOKE ALL ON FUNCTION public.staged_customer_change_eligible(public.reservations,public.customer_booking_access,timestamptz) FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.staged_customer_slot_available(b public.reservations, target_date date, start_min integer, at_time timestamptz)
RETURNS boolean LANGUAGE plpgsql STABLE SET search_path='' AS $fn$
DECLARE
  end_min integer;
  today date := (at_time AT TIME ZONE 'Asia/Tokyo')::date;
BEGIN
  IF target_date IS NULL OR start_min IS NULL OR start_min<0 OR start_min>=2880 OR start_min%15<>0
     OR target_date<today OR target_date>today+6 OR b.course_minutes NOT IN (60,70,90,120,150)
     OR b.course_minutes IS NULL THEN RETURN false; END IF;
  -- The saved coupon snapshot has no coupon id. Do not move discounted bookings to another date until policy is agreed.
  IF COALESCE(b.discount_amount,0)>0 AND target_date<>b.work_date THEN RETURN false; END IF;
  IF ((target_date+make_interval(mins=>start_min)) AT TIME ZONE 'Asia/Tokyo')<at_time+interval '24 hours' THEN RETURN false; END IF;
  IF target_date=b.work_date AND start_min=COALESCE(b.start_day_offset,0)*1440+
     extract(hour FROM b.start_time::time)::integer*60+extract(minute FROM b.start_time::time)::integer THEN RETURN false; END IF;
  end_min:=start_min+b.course_minutes;
  IF NOT EXISTS(
    SELECT 1 FROM public.schedule s JOIN public.therapists t ON t.id=s.therapist_id
    CROSS JOIN LATERAL (SELECT extract(epoch FROM s.start_time::time)::integer/60 AS a,
                               extract(epoch FROM s.end_time::time)::integer/60 AS z) m
    WHERE s.therapist_id=b.therapist_id AND s.work_date=target_date AND t.active
    AND start_min>=m.a AND end_min<=m.z+CASE WHEN m.z<=m.a THEN 1440 ELSE 0 END
  ) THEN RETURN false; END IF;
  RETURN NOT EXISTS(
    SELECT 1 FROM public.reservations r CROSS JOIN LATERAL (
      SELECT (r.work_date-target_date)*1440+COALESCE(r.start_day_offset,0)*1440+extract(epoch FROM r.start_time::time)::integer/60 AS a,
      (r.work_date-target_date)*1440+COALESCE(r.end_day_offset,0)*1440+extract(epoch FROM r.end_time::time)::integer/60 AS z
    ) x WHERE r.therapist_id=b.therapist_id AND r.id<>b.id
    AND r.work_date BETWEEN target_date-1 AND target_date+1
    AND (r.status='confirmed' OR (r.status='hold' AND r.hold_expires_at>at_time))
    AND start_min<x.z+15 AND x.a<end_min+15
  );
END
$fn$;
REVOKE ALL ON FUNCTION public.staged_customer_slot_available(public.reservations,date,integer,timestamptz) FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.customer_booking_change_slots(p_token text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $fn$
DECLARE
  a public.customer_booking_access%ROWTYPE;
  b public.reservations%ROWTYPE;
  at_time timestamptz:=statement_timestamp();
  today date:=(at_time AT TIME ZONE 'Asia/Tokyo')::date;
  result jsonb;
BEGIN
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'Booking link unavailable'; END IF;
  SELECT * INTO a FROM public.customer_booking_access WHERE token_hash=sha256(convert_to(p_token,'UTF8')) AND expires_at>at_time;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking link unavailable'; END IF;
  SELECT * INTO b FROM public.reservations WHERE id::text=a.reservation_id;
  IF NOT FOUND OR NOT public.staged_customer_change_eligible(b,a,at_time) THEN RAISE EXCEPTION 'Booking change unavailable'; END IF;
  SELECT COALESCE(jsonb_agg(jsonb_build_object('work_date',d.work_date,'start_minute',m.start_minute) ORDER BY d.work_date,m.start_minute),'[]'::jsonb)
  INTO result FROM (SELECT today+i AS work_date FROM generate_series(0,6) i) d
  CROSS JOIN generate_series(0,2865,15) m(start_minute)
  WHERE public.staged_customer_slot_available(b,d.work_date,m.start_minute,at_time);
  RETURN result;
END
$fn$;

CREATE FUNCTION public.customer_change_booking(p_token text,p_work_date date,p_start_minute integer)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE
  a public.customer_booking_access%ROWTYPE;
  b public.reservations%ROWTYPE;
  lock_therapist text;
  at_time timestamptz;
  end_min integer;
BEGIN
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'Booking link unavailable'; END IF;
  SELECT * INTO a FROM public.customer_booking_access WHERE token_hash=sha256(convert_to(p_token,'UTF8')) AND expires_at>clock_timestamp() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking link unavailable'; END IF;
  SELECT * INTO b FROM public.reservations WHERE id::text=a.reservation_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Booking change unavailable'; END IF;
  lock_therapist:=b.therapist_id::text;
  PERFORM pg_advisory_xact_lock(hashtextextended(lock_therapist,0));
  SELECT * INTO b FROM public.reservations WHERE id::text=a.reservation_id FOR UPDATE;
  at_time:=clock_timestamp();
  IF NOT FOUND OR b.therapist_id::text IS DISTINCT FROM lock_therapist OR NOT public.staged_customer_change_eligible(b,a,at_time) THEN
    RAISE EXCEPTION 'Booking change unavailable'; END IF;
  IF NOT public.staged_customer_slot_available(b,p_work_date,p_start_minute,at_time) THEN RAISE EXCEPTION 'Slot unavailable'; END IF;
  end_min:=p_start_minute+b.course_minutes;
  UPDATE public.reservations SET work_date=p_work_date,
    start_time=lpad((p_start_minute%1440/60)::text,2,'0')||':'||lpad((p_start_minute%60)::text,2,'0'),
    end_time=lpad((end_min%1440/60)::text,2,'0')||':'||lpad((end_min%60)::text,2,'0'),
    start_day_offset=p_start_minute/1440,end_day_offset=end_min/1440
    WHERE id=b.id;
  UPDATE public.customer_booking_access SET expires_at=((p_work_date+make_interval(mins=>p_start_minute)) AT TIME ZONE 'Asia/Tokyo')+interval '1 day',
    last_changed_at=at_time WHERE reservation_id=a.reservation_id;
  RETURN jsonb_build_object('status','confirmed','work_date',p_work_date,'start_minute',p_start_minute);
END
$fn$;
REVOKE ALL ON FUNCTION public.customer_booking_change_slots(text) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.customer_change_booking(text,date,integer) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.customer_booking_change_slots(text) TO anon,authenticated;
GRANT EXECUTE ON FUNCTION public.customer_change_booking(text,date,integer) TO anon,authenticated;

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
    'can_request_cancel',begins_at>statement_timestamp()
      AND booking.price_finalized_at IS NULL AND access_row.cancellation_state IN ('none','rejected')
  );
END
$fn$;

-- Validate new permissions before committing. No production booking rows are read or modified by these checks.
DO $postflight$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_class WHERE oid='public.customer_booking_access'::regclass AND relrowsecurity)
     OR has_table_privilege('anon','public.customer_booking_access','SELECT,INSERT,UPDATE,DELETE')
     OR has_table_privilege('authenticated','public.customer_booking_access','SELECT,INSERT,UPDATE,DELETE') THEN
    RAISE EXCEPTION 'Unexpected customer access table permissions';
  END IF;
  IF has_function_privilege('anon','public.admin_issue_customer_booking_link(text)','EXECUTE') IS DISTINCT FROM false OR
     NOT has_function_privilege('authenticated','public.admin_issue_customer_booking_link(text)','EXECUTE') THEN
    RAISE EXCEPTION 'Unexpected customer management RPC permissions';
  END IF;
  IF has_function_privilege('anon','public.admin_list_customer_cancellation_requests()','EXECUTE') IS DISTINCT FROM false OR
     NOT has_function_privilege('authenticated','public.admin_list_customer_cancellation_requests()','EXECUTE') THEN
    RAISE EXCEPTION 'Unexpected customer management RPC permissions';
  END IF;
  IF has_function_privilege('anon','public.admin_review_customer_cancellation(text,boolean)','EXECUTE') IS DISTINCT FROM false OR
     NOT has_function_privilege('authenticated','public.admin_review_customer_cancellation(text,boolean)','EXECUTE') THEN
    RAISE EXCEPTION 'Unexpected customer management RPC permissions';
  END IF;
  IF has_function_privilege('anon','public.customer_booking_summary(text)','EXECUTE') IS DISTINCT FROM true OR
     NOT has_function_privilege('authenticated','public.customer_booking_summary(text)','EXECUTE') THEN
    RAISE EXCEPTION 'Unexpected customer management RPC permissions';
  END IF;
  IF has_function_privilege('anon','public.customer_request_booking_cancellation(text)','EXECUTE') IS DISTINCT FROM true OR
     NOT has_function_privilege('authenticated','public.customer_request_booking_cancellation(text)','EXECUTE') THEN
    RAISE EXCEPTION 'Unexpected customer management RPC permissions';
  END IF;
  IF has_function_privilege('anon','public.customer_booking_change_slots(text)','EXECUTE') IS DISTINCT FROM true OR
     NOT has_function_privilege('authenticated','public.customer_booking_change_slots(text)','EXECUTE') THEN
    RAISE EXCEPTION 'Unexpected customer management RPC permissions';
  END IF;
  IF has_function_privilege('anon','public.customer_change_booking(text,date,integer)','EXECUTE') IS DISTINCT FROM true OR
     NOT has_function_privilege('authenticated','public.customer_change_booking(text,date,integer)','EXECUTE') THEN
    RAISE EXCEPTION 'Unexpected customer management RPC permissions';
  END IF;
END
$postflight$;
NOTIFY pgrst,'reload schema';
COMMIT;
