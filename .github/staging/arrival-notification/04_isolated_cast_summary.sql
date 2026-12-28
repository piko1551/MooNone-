-- Isolated project only; extracted read-only portal startup dependencies from 202612220002_cast_shift_link.sql. Do not deploy to production.
CREATE FUNCTION public.cast_shift_identity(p_token text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $identity$
DECLARE cast_id text;
BEGIN
 IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'シフト提出URLが無効です'; END IF;
 SELECT a.therapist_id INTO cast_id FROM public.cast_shift_access a JOIN public.therapists t ON t.id=a.therapist_id
 WHERE a.token_hash=sha256(convert_to(p_token,'UTF8')) AND a.expires_at>clock_timestamp() AND t.active
 FOR UPDATE OF a;
 IF cast_id IS NULL THEN RAISE EXCEPTION 'シフト提出URLが無効です'; END IF;
 RETURN cast_id;
END;
$identity$;
CREATE FUNCTION public.cast_shift_has_booking(p_cast text,p_date date,p_start time,p_end time)
RETURNS boolean LANGUAGE sql VOLATILE SECURITY DEFINER SET search_path='' AS $busy$
 SELECT EXISTS (
  SELECT 1 FROM public.reservations r WHERE r.therapist_id=p_cast
   AND r.work_date BETWEEN p_date-1 AND p_date+1
   AND (r.status='confirmed' OR (r.status='hold' AND r.hold_expires_at>clock_timestamp()))
   AND r.work_date+coalesce(r.start_day_offset,0)+r.start_time::time < p_date+p_end+CASE WHEN p_end<p_start THEN interval '1 day' ELSE interval '0' END
   AND r.work_date+coalesce(r.end_day_offset,0)+r.end_time::time > p_date+p_start
 )
$busy$;
CREATE FUNCTION public.cast_shift_summary(p_token text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $summary$
DECLARE cast_id text; today date; result jsonb;
BEGIN
 cast_id:=public.cast_shift_identity(p_token);
 today:=(statement_timestamp() AT TIME ZONE 'Asia/Tokyo')::date;
 SELECT jsonb_build_object('name',t.name,'today',today,'last_date',today+90,'shifts',
  coalesce((SELECT jsonb_agg(jsonb_build_object('id',s.id,'work_date',s.work_date,
   'start_time',left(s.start_time,5),'end_time',left(s.end_time,5),
   'can_edit',s.work_date+s.start_time::time>(clock_timestamp() AT TIME ZONE 'Asia/Tokyo') AND NOT public.cast_shift_has_booking(cast_id,s.work_date,s.start_time::time,s.end_time::time))
   ORDER BY s.work_date,s.start_time) FROM public.schedule s WHERE s.therapist_id=cast_id AND s.work_date BETWEEN today AND today+90),'[]'::jsonb))
 INTO result FROM public.therapists t WHERE t.id=cast_id AND t.active;
 IF result IS NULL THEN RAISE EXCEPTION 'シフト提出URLが無効です'; END IF;
 RETURN result;
END;
$summary$;

REVOKE ALL ON FUNCTION public.cast_shift_identity(text),public.cast_shift_has_booking(text,date,time,time),public.cast_shift_summary(text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.cast_shift_summary(text) TO anon,authenticated;
NOTIFY pgrst,'reload schema';
