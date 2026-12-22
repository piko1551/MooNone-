BEGIN;
CREATE OR REPLACE FUNCTION public.moonone_check_shift_overlap()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE a integer; b integer;
BEGIN
 IF NEW.start_time IS NULL OR NEW.end_time IS NULL OR NEW.start_time !~ '^([01]?[0-9]|2[0-3]):[0-5][0-9](:00)?$' OR NEW.end_time !~ '^([01]?[0-9]|2[0-3]):[0-5][0-9](:00)?$' THEN RAISE EXCEPTION 'invalid shift time'; END IF;
 a:=split_part(NEW.start_time,':',1)::int*60+split_part(NEW.start_time,':',2)::int;
 b:=split_part(NEW.end_time,':',1)::int*60+split_part(NEW.end_time,':',2)::int;
 IF a=b THEN RAISE EXCEPTION 'invalid shift duration'; END IF;
 IF b<a THEN b:=b+1440; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended(NEW.therapist_id,0));
 IF EXISTS (
 SELECT 1 FROM public.schedule s
 CROSS JOIN LATERAL (SELECT split_part(s.start_time,':',1)::int*60+split_part(s.start_time,':',2)::int AS x,split_part(s.end_time,':',1)::int*60+split_part(s.end_time,':',2)::int AS y) m
 WHERE s.therapist_id=NEW.therapist_id AND s.id IS DISTINCT FROM NEW.id
 AND s.work_date BETWEEN NEW.work_date-1 AND NEW.work_date+1
 AND a<(s.work_date-NEW.work_date)*1440+m.y+CASE WHEN m.y<=m.x THEN 1440 ELSE 0 END
 AND (s.work_date-NEW.work_date)*1440+m.x<b
 ) THEN RAISE EXCEPTION '出勤時間が重複しています'; END IF;
 RETURN NEW;
END;
$$;
CREATE TRIGGER moonone_check_shift_overlap BEFORE INSERT OR UPDATE OF therapist_id,work_date,start_time,end_time ON public.schedule FOR EACH ROW EXECUTE FUNCTION public.moonone_check_shift_overlap();
DROP INDEX public.schedule_therapist_work_date_unique;
CREATE INDEX schedule_therapist_work_date_idx ON public.schedule(therapist_id,work_date);
COMMIT;