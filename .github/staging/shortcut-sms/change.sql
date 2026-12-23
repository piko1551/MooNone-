BEGIN;
CREATE OR REPLACE FUNCTION public.staged_customer_change_eligible(b public.reservations, a public.customer_booking_access, at_time timestamptz)
RETURNS boolean LANGUAGE sql STABLE SET search_path='' AS $fn$
 SELECT COALESCE(b.status='confirmed' AND b.price_finalized_at IS NULL
 AND a.cancellation_state IN ('none','rejected') AND a.expires_at>at_time
 AND ((b.work_date+COALESCE(b.start_day_offset,0)+b.start_time::time) AT TIME ZONE 'Asia/Tokyo') >= at_time+interval '1 hour'
 AND NOT EXISTS(SELECT 1 FROM public.reward_records rr WHERE rr.reservation_id::text=b.id::text)
 AND NOT EXISTS(SELECT 1 FROM public.store_sales ss WHERE ss.reservation_id::text=b.id::text),false)
$fn$;
REVOKE ALL ON FUNCTION public.staged_customer_change_eligible(public.reservations,public.customer_booking_access,timestamptz) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.staged_customer_slot_available(b public.reservations, target_date date, start_min integer, at_time timestamptz)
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
  IF ((target_date+make_interval(mins=>start_min)) AT TIME ZONE 'Asia/Tokyo')<at_time+interval '1 hour' THEN RETURN false; END IF;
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

CREATE OR REPLACE FUNCTION public.customer_booking_change_slots(p_token text)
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

CREATE OR REPLACE FUNCTION public.customer_change_booking(p_token text,p_work_date date,p_start_minute integer)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE
  a public.customer_booking_access%ROWTYPE;
  b public.reservations%ROWTYPE;
  lock_therapist text;
  at_time timestamptz;
  end_min integer;
  code text; phone text;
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
  phone:=regexp_replace(coalesce(b.customer_phone,''),'[^0-9]','','g');
  IF phone ~ '^81[789]0[0-9]{8}$' THEN phone:='0'||substring(phone,3); END IF;
  IF phone ~ '^0[789]0[0-9]{8}$' AND EXISTS(SELECT 1 FROM public.shortcut_confirm_key WHERE singleton) THEN
    code:=replace(gen_random_uuid()::text,'-','');
    INSERT INTO public.shortcut_change_notice(code_hash,reservation_id,phone,changed_at,work_date,start_minute,expires_at)
    VALUES(sha256(convert_to(code,'UTF8')),a.reservation_id,phone,at_time,p_work_date,p_start_minute,at_time+interval '1 day')
    ON CONFLICT(reservation_id) DO UPDATE SET code_hash=EXCLUDED.code_hash,phone=EXCLUDED.phone,changed_at=EXCLUDED.changed_at,work_date=EXCLUDED.work_date,start_minute=EXCLUDED.start_minute,expires_at=EXCLUDED.expires_at,consumed_at=NULL;
    RETURN jsonb_build_object('status','confirmed','work_date',p_work_date,'start_minute',p_start_minute,'notice_code',code);
  END IF;
  RETURN jsonb_build_object('status','confirmed','work_date',p_work_date,'start_minute',p_start_minute);
END
$fn$;
REVOKE ALL ON FUNCTION public.customer_booking_change_slots(text) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.customer_change_booking(text,date,integer) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.customer_booking_change_slots(text) TO anon,authenticated;
GRANT EXECUTE ON FUNCTION public.customer_change_booking(text,date,integer) TO anon,authenticated;


NOTIFY pgrst,'reload schema';
COMMIT;
