BEGIN;
CREATE FUNCTION public.guard_reservation_extension()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE old_minutes integer:=coalesce(OLD.extension_minutes,0); new_minutes integer:=coalesce(NEW.extension_minutes,0);
 start_at timestamp; old_end timestamp; new_end timestamp; cast_id text; now_jst timestamp:=clock_timestamp() AT TIME ZONE 'Asia/Tokyo';
BEGIN
 IF OLD.price_finalized_at IS NOT NULL THEN RETURN NEW; END IF;
 IF old_minutes=0 AND new_minutes=0 THEN
  IF coalesce(NEW.extension_fee,0)<>0 THEN RAISE EXCEPTION '延長料金は延長登録から入力してください'; END IF;
  RETURN NEW;
 END IF;
 IF NEW.therapist_id IS DISTINCT FROM OLD.therapist_id OR NEW.work_date IS DISTINCT FROM OLD.work_date
 OR NEW.start_time IS DISTINCT FROM OLD.start_time OR NEW.start_day_offset IS DISTINCT FROM OLD.start_day_offset
 OR NEW.course_minutes IS DISTINCT FROM OLD.course_minutes OR NEW.total_amount IS DISTINCT FROM OLD.total_amount
 OR (NEW.status IS DISTINCT FROM OLD.status AND NOT (OLD.status='confirmed' AND NEW.status::text IN ('cancelled','canceled')))
 THEN RAISE EXCEPTION '延長登録済みの予約は日時・コースを変更できません'; END IF;
 IF new_minutes<old_minutes OR new_minutes<0 OR new_minutes%15<>0 OR new_minutes>1440 OR coalesce(NEW.extension_fee,0)<>new_minutes/15*3000
 THEN RAISE EXCEPTION '延長時間と延長料金を確認してください'; END IF;
 start_at:=OLD.work_date+coalesce(OLD.start_day_offset,0)+OLD.start_time::time;
 old_end:=OLD.work_date+coalesce(OLD.end_day_offset,0)+OLD.end_time::time;
 new_end:=NEW.work_date+coalesce(NEW.end_day_offset,0)+NEW.end_time::time;
 IF old_end<>start_at+make_interval(mins=>OLD.course_minutes+old_minutes)
   OR new_end<>start_at+make_interval(mins=>NEW.course_minutes+new_minutes)
 THEN RAISE EXCEPTION '延長時間と予約枠が一致していません'; END IF;
 IF new_minutes=old_minutes THEN
  IF NEW.extension_fee IS DISTINCT FROM OLD.extension_fee OR NEW.end_time IS DISTINCT FROM OLD.end_time OR NEW.end_day_offset IS DISTINCT FROM OLD.end_day_offset
  THEN RAISE EXCEPTION '延長登録済みの終了時刻・料金は変更できません'; END IF;
  RETURN NEW;
 END IF;
 IF OLD.status<>'confirmed' OR NEW.status<>'confirmed' OR NEW.price_finalized_at IS NOT NULL OR old_end<=now_jst THEN RAISE EXCEPTION '確定済みで終了前の予約のみ延長できます'; END IF;
 cast_id:=OLD.therapist_id::text;
 PERFORM pg_advisory_xact_lock(hashtextextended(cast_id,0));
 IF NOT EXISTS(SELECT 1 FROM public.schedule s JOIN public.therapists t ON t.id=s.therapist_id
   WHERE s.therapist_id=cast_id AND s.work_date=OLD.work_date AND t.active
   AND s.work_date+s.start_time::time<=start_at
   AND s.work_date+s.end_time::time+CASE WHEN s.end_time::time<=s.start_time::time THEN interval '1 day' ELSE interval '0' END>=new_end)
 THEN RAISE EXCEPTION '出勤時間を超えるため延長できません'; END IF;
 IF EXISTS(SELECT 1 FROM public.reservations r WHERE r.therapist_id::text=cast_id AND r.id::text<>OLD.id::text
  AND r.work_date BETWEEN OLD.work_date-1 AND OLD.work_date+1
  AND (r.status='confirmed' OR (r.status='hold' AND r.hold_expires_at>clock_timestamp()))
  AND r.work_date+coalesce(r.start_day_offset,0)+r.start_time::time < new_end+interval '15 minutes'
  AND r.work_date+coalesce(r.end_day_offset,0)+r.end_time::time > start_at-interval '15 minutes')
 THEN RAISE EXCEPTION '次の予約・仮押さえまたは15分の間隔に重なるため延長できません'; END IF;
 RETURN NEW;
END;
$fn$;
CREATE TRIGGER zz_reservation_extension_guard BEFORE UPDATE ON public.reservations FOR EACH ROW EXECUTE FUNCTION public.guard_reservation_extension();
REVOKE ALL ON FUNCTION public.guard_reservation_extension() FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.admin_extend_reservation(p_reservation_id text,p_expected_minutes integer,p_add_minutes integer,p_expected_end_at timestamp,p_expected_therapist_id text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE cast_id text; r public.reservations%rowtype; saved public.reservations%rowtype; new_minutes integer; next_end timestamp;
BEGIN
 IF public.is_admin() IS NOT TRUE THEN RAISE EXCEPTION '管理者権限が必要です' USING ERRCODE='42501'; END IF;
 IF p_add_minutes IS NULL OR p_add_minutes<15 OR p_add_minutes>1440 OR p_add_minutes%15<>0 OR p_expected_minutes IS NULL OR p_expected_minutes<0 OR p_expected_end_at IS NULL OR p_expected_therapist_id IS NULL THEN RAISE EXCEPTION '15分単位で延長時間を指定してください'; END IF;
 SELECT therapist_id::text INTO cast_id FROM public.reservations WHERE id::text=p_reservation_id;
 IF cast_id IS NULL THEN RAISE EXCEPTION '予約が見つかりません'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended(cast_id,0));
 SELECT * INTO r FROM public.reservations WHERE id::text=p_reservation_id FOR UPDATE;
 IF NOT FOUND OR r.therapist_id::text<>cast_id OR r.price_finalized_at IS NOT NULL OR r.status<>'confirmed'
   OR coalesce(r.extension_minutes,0)<>p_expected_minutes OR r.therapist_id::text<>p_expected_therapist_id
   OR r.work_date+coalesce(r.end_day_offset,0)+r.end_time::time<>p_expected_end_at
 THEN RAISE EXCEPTION '予約が変更されました。最新情報を確認してください'; END IF;
 new_minutes:=coalesce(r.extension_minutes,0)+p_add_minutes;
 IF new_minutes>1440 THEN RAISE EXCEPTION '延長時間を確認してください'; END IF;
 next_end:=r.work_date+coalesce(r.end_day_offset,0)+r.end_time::time+make_interval(mins=>p_add_minutes);
 UPDATE public.reservations SET end_time=to_char(next_end,'HH24:MI'),end_day_offset=next_end::date-r.work_date,
  extension_minutes=new_minutes,extension_fee=new_minutes/15*3000
 WHERE id::text=p_reservation_id RETURNING * INTO saved;
 RETURN to_jsonb(saved);
END;
$fn$;
REVOKE ALL ON FUNCTION public.admin_extend_reservation(text,integer,integer,timestamp,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.admin_extend_reservation(text,integer,integer,timestamp,text) TO authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
