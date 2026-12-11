BEGIN;
DO $patch$
DECLARE
 f text;
 oldpart text;
 newpart text;
BEGIN
 f := pg_get_functiondef('public.create_hold(text,date,text,integer)'::regprocedure);
 oldpart := substring(f from 'SELECT s\.start_time,s\.end_time INTO sh[\s\S]*?v_ne := v_abs \+ p_course_minutes;');
 IF oldpart IS NULL THEN RAISE EXCEPTION 'create_hold definition mismatch'; END IF;
 newpart := $body$
 SELECT q.a INTO v_abs
 FROM public.schedule s
 JOIN public.therapists t ON t.id=s.therapist_id
 CROSS JOIN LATERAL (SELECT split_part(s.start_time,':',1)::int*60+split_part(s.start_time,':',2)::int AS a, split_part(s.end_time,':',1)::int*60+split_part(s.end_time,':',2)::int AS b) m
 CROSS JOIN LATERAL (VALUES(v_ns),(v_ns+1440)) q(a)
 WHERE s.therapist_id=p_therapist_id AND s.work_date=p_work_date AND t.active
 AND q.a>=m.a AND q.a+p_course_minutes<=m.b+CASE WHEN m.b<=m.a THEN 1440 ELSE 0 END
 ORDER BY q.a LIMIT 1;
 IF NOT FOUND THEN RAISE EXCEPTION 'outside shift'; END IF;
 v_ne := v_abs+p_course_minutes;
 $body$;
 f:=replace(f,oldpart,newpart);
 oldpart:=substring(f from 'IF EXISTS \(SELECT 1 FROM public\.reservations r, LATERAL[\s\S]*?THEN RAISE EXCEPTION ''slot taken''; END IF;');
 IF oldpart IS NULL THEN RAISE EXCEPTION 'collision definition mismatch'; END IF;
 f:=replace(f,oldpart,$body$
 IF EXISTS (SELECT 1 FROM public.reservations r CROSS JOIN LATERAL (
 SELECT (r.work_date-p_work_date)*1440+coalesce(r.start_day_offset,0)*1440+split_part(r.start_time,':',1)::int*60+split_part(r.start_time,':',2)::int AS a,
 (r.work_date-p_work_date)*1440+coalesce(r.end_day_offset,0)*1440+split_part(r.end_time,':',1)::int*60+split_part(r.end_time,':',2)::int AS b
 ) x WHERE r.therapist_id=p_therapist_id AND r.work_date BETWEEN p_work_date-1 AND p_work_date+1 AND (r.status='confirmed' OR (r.status='hold' AND r.hold_expires_at>now())) AND v_abs<x.b+15 AND x.a<v_ne+15) THEN RAISE EXCEPTION 'slot taken'; END IF;
 $body$);
 IF strpos(f,'v_end := v_ns + p_course_minutes;')=0 OR strpos(f,'start_time,end_time,end_day_offset,course_minutes')=0 OR strpos(f,'v_end/1440,p_course_minutes')=0 OR strpos(f,'pg_advisory_xact_lock(hashtext(p_therapist_id || p_work_date::text))')=0 THEN RAISE EXCEPTION 'hold insert mismatch'; END IF;
 f:=replace(f,'v_end := v_ns + p_course_minutes;','v_end := v_ne;');
 f:=replace(f,'start_time,end_time,end_day_offset,course_minutes','start_time,end_time,start_day_offset,end_day_offset,course_minutes');
 f:=replace(f,'v_end/1440,p_course_minutes','v_abs/1440,v_end/1440,p_course_minutes');
 f:=replace(f,'pg_advisory_xact_lock(hashtext(p_therapist_id || p_work_date::text))','pg_advisory_xact_lock(hashtextextended(p_therapist_id,0))');
 EXECUTE f;
 f:=pg_get_functiondef('public.admin_save_reservation(text,text,date,text,integer,text,text,text)'::regprocedure);
 oldpart:=substring(f from 'SELECT s\.start_time,s\.end_time INTO sh[\s\S]*?IF v_start_min < v_shift_start OR v_end_min > v_shift_end THEN RAISE EXCEPTION ''outside shift''; END IF;');
 IF oldpart IS NULL THEN RAISE EXCEPTION 'admin definition mismatch'; END IF;
 f:=replace(f,oldpart,$body$
 SELECT q.a INTO v_shift_start
 FROM public.schedule s JOIN public.therapists t ON t.id=s.therapist_id
 CROSS JOIN LATERAL (SELECT split_part(s.start_time,':',1)::int*60+split_part(s.start_time,':',2)::int AS a, split_part(s.end_time,':',1)::int*60+split_part(s.end_time,':',2)::int AS b) m
 CROSS JOIN LATERAL (VALUES(v_start_min),(v_start_min+1440)) q(a)
 WHERE s.therapist_id=p_therapist_id AND s.work_date=p_work_date AND t.active
 AND q.a>=m.a AND q.a+p_course_minutes<=m.b+CASE WHEN m.b<=m.a THEN 1440 ELSE 0 END
 ORDER BY q.a LIMIT 1;
 IF NOT FOUND THEN RAISE EXCEPTION 'outside shift'; END IF;
 v_start_min:=v_shift_start;
 v_start_offset:=v_start_min/1440;
 v_end_min:=v_start_min+p_course_minutes;
 v_end_offset:=v_end_min/1440;
 $body$);
 EXECUTE f;
END;
$patch$;
COMMIT;