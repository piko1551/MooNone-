BEGIN;
CREATE TABLE public.cast_shift_access (
 therapist_id text PRIMARY KEY REFERENCES public.therapists(id) ON DELETE CASCADE,
 token_hash bytea NOT NULL UNIQUE,
 expires_at timestamptz NOT NULL,
 issued_at timestamptz NOT NULL DEFAULT statement_timestamp()
);
ALTER TABLE public.cast_shift_access ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.cast_shift_access FROM PUBLIC, anon, authenticated;

CREATE FUNCTION public.admin_issue_cast_shift_link(p_therapist_id text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $issue$
DECLARE token text;
BEGIN
 IF public.is_admin() IS NOT TRUE THEN RAISE EXCEPTION '管理者権限が必要です' USING ERRCODE='42501'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.therapists WHERE id=p_therapist_id AND active) THEN RAISE EXCEPTION '公開中のキャストを選択してください'; END IF;
 token:=replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-','');
 INSERT INTO public.cast_shift_access(therapist_id,token_hash,expires_at)
 VALUES(p_therapist_id,sha256(convert_to(token,'UTF8')),statement_timestamp()+interval '180 days')
 ON CONFLICT(therapist_id) DO UPDATE SET token_hash=EXCLUDED.token_hash,expires_at=EXCLUDED.expires_at,issued_at=statement_timestamp();
 RETURN token;
END;
$issue$;
CREATE FUNCTION public.admin_revoke_cast_shift_link(p_therapist_id text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $revoke$
BEGIN
 IF public.is_admin() IS NOT TRUE THEN RAISE EXCEPTION '管理者権限が必要です' USING ERRCODE='42501'; END IF;
 DELETE FROM public.cast_shift_access WHERE therapist_id=p_therapist_id;
 RETURN true;
END;
$revoke$;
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
CREATE FUNCTION public.cast_shift_save(p_token text,p_shift_id text,p_work_date date,p_start_time time,p_end_time time)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $save$
DECLARE cast_id text; today date; existing public.schedule%rowtype; saved public.schedule%rowtype;
BEGIN
 cast_id:=public.cast_shift_identity(p_token);
 PERFORM pg_advisory_xact_lock(hashtextextended(cast_id,0));
 today:=(clock_timestamp() AT TIME ZONE 'Asia/Tokyo')::date;
 IF p_work_date IS NULL OR p_work_date<today OR p_work_date>today+90 OR p_start_time IS NULL OR p_end_time IS NULL
  OR p_start_time=p_end_time OR date_part('minute',p_start_time)::int%15<>0 OR date_part('minute',p_end_time)::int%15<>0
  OR date_part('second',p_start_time)<>0 OR date_part('second',p_end_time)<>0
  OR p_start_time>=time '24:00' OR p_end_time>=time '24:00'
  OR p_work_date+p_start_time<=(clock_timestamp() AT TIME ZONE 'Asia/Tokyo')
 THEN RAISE EXCEPTION '未来の出勤日と15分単位の開始・終了時刻を指定してください'; END IF;
 IF p_shift_id IS NOT NULL THEN
  SELECT * INTO existing FROM public.schedule WHERE id=p_shift_id AND therapist_id=cast_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION '出勤情報が見つかりません'; END IF;
  IF existing.work_date+existing.start_time::time<=(clock_timestamp() AT TIME ZONE 'Asia/Tokyo')
    OR public.cast_shift_has_booking(cast_id,existing.work_date,existing.start_time::time,existing.end_time::time)
  THEN RAISE EXCEPTION '予約があるか開始済みのシフトです。店長へLINEで連絡してください'; END IF;
  UPDATE public.schedule SET work_date=p_work_date,start_time=left(p_start_time::text,5),end_time=left(p_end_time::text,5)
   WHERE id=p_shift_id AND therapist_id=cast_id RETURNING * INTO saved;
 ELSE
  SELECT * INTO saved FROM public.schedule WHERE therapist_id=cast_id AND work_date=p_work_date AND start_time::time=p_start_time AND end_time::time=p_end_time LIMIT 1;
  IF NOT FOUND THEN
   INSERT INTO public.schedule(therapist_id,work_date,start_time,end_time)
   VALUES(cast_id,p_work_date,left(p_start_time::text,5),left(p_end_time::text,5)) RETURNING * INTO saved;
  END IF;
 END IF;
 RETURN jsonb_build_object('id',saved.id,'work_date',saved.work_date,'start_time',left(saved.start_time,5),'end_time',left(saved.end_time,5));
END;
$save$;
CREATE FUNCTION public.cast_shift_delete(p_token text,p_shift_id text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $delete$
DECLARE cast_id text; existing public.schedule%rowtype;
BEGIN
 cast_id:=public.cast_shift_identity(p_token);
 PERFORM pg_advisory_xact_lock(hashtextextended(cast_id,0));
 SELECT * INTO existing FROM public.schedule WHERE id=p_shift_id AND therapist_id=cast_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION '出勤情報が見つかりません'; END IF;
 IF existing.work_date+existing.start_time::time<=(clock_timestamp() AT TIME ZONE 'Asia/Tokyo')
   OR public.cast_shift_has_booking(cast_id,existing.work_date,existing.start_time::time,existing.end_time::time)
 THEN RAISE EXCEPTION '予約があるか開始済みのシフトです。店長へLINEで連絡してください'; END IF;
 DELETE FROM public.schedule WHERE id=p_shift_id AND therapist_id=cast_id;
 RETURN true;
END;
$delete$;
REVOKE ALL ON FUNCTION public.cast_shift_identity(text), public.cast_shift_has_booking(text,date,time,time) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.admin_issue_cast_shift_link(text),public.admin_revoke_cast_shift_link(text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.admin_issue_cast_shift_link(text),public.admin_revoke_cast_shift_link(text) TO authenticated;
REVOKE ALL ON FUNCTION public.cast_shift_summary(text),public.cast_shift_save(text,text,date,time,time),public.cast_shift_delete(text,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.cast_shift_summary(text),public.cast_shift_save(text,text,date,time,time),public.cast_shift_delete(text,text) TO anon,authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
