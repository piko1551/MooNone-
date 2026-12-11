CREATE OR REPLACE FUNCTION public.create_hold(p_therapist_id text,p_work_date date,p_start_time text,p_course_minutes integer)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
 v_now timestamp := now() AT TIME ZONE 'Asia/Tokyo';
 v_today date := (now() AT TIME ZONE 'Asia/Tokyo')::date;
 v_ns int; v_abs int; v_ne int; v_ip text; v_id text;
BEGIN
 IF p_course_minutes IS NULL OR p_course_minutes NOT IN (60,70,90,120,150) THEN RAISE EXCEPTION 'invalid course'; END IF;
 IF p_start_time IS NULL OR p_start_time !~ '^([01]?[0-9]|2[0-3]):[0-5][0-9]$' THEN RAISE EXCEPTION 'invalid time'; END IF;
 v_ns:=split_part(p_start_time,':',1)::int*60+split_part(p_start_time,':',2)::int;
 IF v_ns%15<>0 THEN RAISE EXCEPTION 'invalid time'; END IF;
 IF p_work_date IS NULL OR p_work_date < (v_today - (CASE WHEN v_now::time < time '05:00' THEN 1 ELSE 0 END)) OR p_work_date>v_today+6 THEN RAISE EXCEPTION 'invalid date'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended(p_therapist_id,0));
 DELETE FROM public.reservations WHERE status='hold' AND hold_expires_at<now()-interval '1 day';
 BEGIN
 v_ip:=split_part(COALESCE(current_setting('request.headers',true)::json->>'x-forwarded-for',''),',',1);
 EXCEPTION WHEN OTHERS THEN v_ip:=NULL;
 END;
 IF COALESCE(v_ip,'')<>'' AND (SELECT count(*) FROM public.reservations WHERE status='hold' AND hold_expires_at>now() AND client_ip=v_ip)>=2 THEN RAISE EXCEPTION 'too many holds'; END IF;
 SELECT q.a INTO v_abs
 FROM public.schedule s JOIN public.therapists t ON t.id=s.therapist_id
 CROSS JOIN LATERAL (SELECT split_part(s.start_time,':',1)::int*60+split_part(s.start_time,':',2)::int AS a,split_part(s.end_time,':',1)::int*60+split_part(s.end_time,':',2)::int AS b) m
 CROSS JOIN LATERAL (VALUES(v_ns),(v_ns+1440)) q(a)
 WHERE s.therapist_id=p_therapist_id AND s.work_date=p_work_date AND t.active
 AND q.a>=m.a AND q.a+p_course_minutes<=m.b+CASE WHEN m.b<=m.a THEN 1440 ELSE 0 END
 ORDER BY q.a LIMIT 1;
 IF NOT FOUND THEN RAISE EXCEPTION 'outside shift'; END IF;
 IF p_work_date + make_interval(mins=>v_abs) < v_now THEN RAISE EXCEPTION 'past time'; END IF;
 v_ne:=v_abs+p_course_minutes;
 IF EXISTS (SELECT 1 FROM public.reservations r CROSS JOIN LATERAL (
 SELECT (r.work_date-p_work_date)*1440+coalesce(r.start_day_offset,0)*1440+split_part(r.start_time,':',1)::int*60+split_part(r.start_time,':',2)::int AS a,
 (r.work_date-p_work_date)*1440+coalesce(r.end_day_offset,0)*1440+split_part(r.end_time,':',1)::int*60+split_part(r.end_time,':',2)::int AS b
 ) x WHERE r.therapist_id=p_therapist_id AND r.work_date BETWEEN p_work_date-1 AND p_work_date+1 AND (r.status='confirmed' OR (r.status='hold' AND r.hold_expires_at>now())) AND v_abs<x.b+15 AND x.a<v_ne+15) THEN RAISE EXCEPTION 'slot taken'; END IF;
 INSERT INTO public.reservations(therapist_id,work_date,start_time,end_time,start_day_offset,end_day_offset,course_minutes,payment_method,status,hold_expires_at,client_ip)
 VALUES(p_therapist_id,p_work_date,lpad((v_ns/60)::text,2,'0')||':'||lpad((v_ns%60)::text,2,'0'),lpad((v_ne%1440/60)::text,2,'0')||':'||lpad((v_ne%60)::text,2,'0'),v_abs/1440,v_ne/1440,p_course_minutes,'現金','hold',now()+interval '30 minutes',NULLIF(v_ip,'')) RETURNING id::text INTO v_id;
 RETURN v_id;
END;
$function$;