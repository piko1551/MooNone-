CREATE OR REPLACE FUNCTION public.admin_save_reservation(p_reservation_id text,p_therapist_id text,p_work_date date,p_start_time text,p_course_minutes integer,p_customer_name text,p_customer_phone text,p_oil_type text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
 v_start_min integer; v_end_min integer; v_start_offset integer; v_end_offset integer; v_shift_start integer; v_oil_fee integer; v_course_fee integer; v_nomination_fee integer:=2000; v_total integer; v_id text;
BEGIN
 IF public.is_admin() IS NOT TRUE THEN RAISE EXCEPTION 'not authorized'; END IF;
 IF p_course_minutes IS NULL OR p_course_minutes NOT IN (60,70,90,120,150) THEN RAISE EXCEPTION 'invalid course'; END IF;
 IF p_oil_type IS NULL OR p_oil_type NOT IN ('ノーマルオイル','ディープオイル','極みオイル') THEN RAISE EXCEPTION 'invalid oil'; END IF;
 IF p_start_time IS NULL OR p_start_time !~ '^([01]?[0-9]|2[0-3]):[0-5][0-9]$' THEN RAISE EXCEPTION 'invalid time'; END IF;
 v_start_min:=split_part(p_start_time,':',1)::integer*60+split_part(p_start_time,':',2)::integer;
 IF v_start_min%15<>0 THEN RAISE EXCEPTION 'invalid time interval'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended(p_therapist_id,0));
 SELECT q.a INTO v_shift_start FROM public.schedule s JOIN public.therapists t ON t.id=s.therapist_id
 CROSS JOIN LATERAL (SELECT split_part(s.start_time,':',1)::int*60+split_part(s.start_time,':',2)::int AS a,split_part(s.end_time,':',1)::int*60+split_part(s.end_time,':',2)::int AS b) m
 CROSS JOIN LATERAL (VALUES(v_start_min),(v_start_min+1440)) q(a)
 WHERE s.therapist_id=p_therapist_id AND s.work_date=p_work_date AND t.active=true AND q.a>=m.a AND q.a+p_course_minutes<=m.b+CASE WHEN m.b<=m.a THEN 1440 ELSE 0 END ORDER BY q.a LIMIT 1;
 IF NOT FOUND THEN RAISE EXCEPTION 'outside shift'; END IF;
 v_start_min:=v_shift_start; v_start_offset:=v_start_min/1440; v_end_min:=v_start_min+p_course_minutes; v_end_offset:=v_end_min/1440;
 IF p_reservation_id IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.reservations WHERE id=p_reservation_id) THEN RAISE EXCEPTION 'reservation not found'; END IF;
 IF EXISTS(SELECT 1 FROM public.reservations r CROSS JOIN LATERAL (
 SELECT (r.work_date-p_work_date)*1440+coalesce(r.start_day_offset,0)*1440+split_part(r.start_time,':',1)::int*60+split_part(r.start_time,':',2)::int AS a,
 (r.work_date-p_work_date)*1440+coalesce(r.end_day_offset,0)*1440+split_part(r.end_time,':',1)::int*60+split_part(r.end_time,':',2)::int AS b
 ) x WHERE r.therapist_id=p_therapist_id AND r.work_date BETWEEN p_work_date-1 AND p_work_date+1 AND (p_reservation_id IS NULL OR r.id<>p_reservation_id) AND (r.status='confirmed' OR (r.status='hold' AND r.hold_expires_at>now())) AND v_start_min<x.b+15 AND x.a<v_end_min+15) THEN RAISE EXCEPTION 'slot taken'; END IF;
 v_course_fee:=CASE p_course_minutes WHEN 60 THEN 16000 WHEN 70 THEN 18000 WHEN 90 THEN 22000 WHEN 120 THEN 27000 WHEN 150 THEN 32000 END;
 v_oil_fee:=CASE p_oil_type WHEN 'ノーマルオイル' THEN 0 WHEN 'ディープオイル' THEN 2000 WHEN '極みオイル' THEN 3000 END;
 v_total:=v_course_fee+v_nomination_fee+v_oil_fee;
 IF p_reservation_id IS NULL THEN
 INSERT INTO public.reservations(therapist_id,work_date,start_time,end_time,start_day_offset,end_day_offset,course_minutes,customer_name,customer_phone,payment_method,status,oil_type,oil_fee,nomination_fee,course_fee,total_amount)
 VALUES(p_therapist_id,p_work_date,lpad((v_start_min%1440/60)::text,2,'0')||':'||lpad((v_start_min%60)::text,2,'0'),lpad((v_end_min%1440/60)::text,2,'0')||':'||lpad((v_end_min%60)::text,2,'0'),v_start_offset,v_end_offset,p_course_minutes,p_customer_name,NULLIF(p_customer_phone,''),'現金','confirmed',p_oil_type,v_oil_fee,v_nomination_fee,v_course_fee,v_total) RETURNING id INTO v_id;
 ELSE
 UPDATE public.reservations SET therapist_id=p_therapist_id,work_date=p_work_date,start_time=lpad((v_start_min%1440/60)::text,2,'0')||':'||lpad((v_start_min%60)::text,2,'0'),end_time=lpad((v_end_min%1440/60)::text,2,'0')||':'||lpad((v_end_min%60)::text,2,'0'),start_day_offset=v_start_offset,end_day_offset=v_end_offset,course_minutes=p_course_minutes,customer_name=p_customer_name,customer_phone=NULLIF(p_customer_phone,''),payment_method='現金',status='confirmed',hold_expires_at=NULL,oil_type=p_oil_type,oil_fee=v_oil_fee,nomination_fee=v_nomination_fee,course_fee=v_course_fee,total_amount=v_total WHERE id=p_reservation_id RETURNING id INTO v_id;
 END IF;
 RETURN v_id;
END;
$function$;