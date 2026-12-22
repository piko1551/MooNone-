\set ON_ERROR_STOP on
CREATE ROLE anon NOLOGIN;
CREATE ROLE authenticated NOLOGIN;
CREATE TABLE public.therapists(id text PRIMARY KEY,active boolean NOT NULL);
CREATE TABLE public.schedule(id text PRIMARY KEY DEFAULT gen_random_uuid()::text,therapist_id text,work_date date,start_time text,end_time text);
CREATE TABLE public.reservations(id text PRIMARY KEY,therapist_id text,work_date date,start_time text,end_time text,start_day_offset integer DEFAULT 0,end_day_offset integer DEFAULT 0,course_minutes integer,total_amount integer,status text,hold_expires_at timestamptz,extension_minutes integer,extension_fee integer,price_finalized_at timestamptz);
CREATE VIEW public.public_busy AS SELECT therapist_id,work_date,start_time,end_time,start_day_offset,end_day_offset FROM public.reservations WHERE status='confirmed' OR (status='hold' AND hold_expires_at>now());
GRANT SELECT ON public.public_busy TO anon,authenticated;
CREATE FUNCTION public.is_admin() RETURNS boolean LANGUAGE sql AS $fn$ SELECT coalesce(current_setting('test.admin',true),'')='yes' $fn$;
\ir extension.sql
INSERT INTO public.therapists VALUES ('a',true),('b',true);
INSERT INTO public.schedule(therapist_id,work_date,start_time,end_time) VALUES ('a',(now() AT TIME ZONE 'Asia/Tokyo')::date+1,'12:00','20:00'),('b',(now() AT TIME ZONE 'Asia/Tokyo')::date+1,'22:00','04:00');
INSERT INTO public.reservations(id,therapist_id,work_date,start_time,end_time,course_minutes,total_amount,status) VALUES
 ('own','a',(now() AT TIME ZONE 'Asia/Tokyo')::date+1,'12:00','13:00',60,18000,'confirmed'),
 ('next','a',(now() AT TIME ZONE 'Asia/Tokyo')::date+1,'13:45','14:45',60,18000,'hold'),
 ('night','b',(now() AT TIME ZONE 'Asia/Tokyo')::date+1,'22:45','23:45',60,18000,'confirmed');
UPDATE public.reservations SET hold_expires_at=now()+interval '1 hour' WHERE id='next';
SET ROLE authenticated;
DO $test$
DECLARE d date:=(now() AT TIME ZONE 'Asia/Tokyo')::date+1;
BEGIN
 IF has_function_privilege('anon','public.admin_extend_reservation(text,integer,integer,timestamp,text)','EXECUTE') OR has_function_privilege('authenticated','public.guard_reservation_extension()','EXECUTE') THEN RAISE EXCEPTION 'Unexpected function ACL'; END IF;
 BEGIN PERFORM public.admin_extend_reservation('own',0,15,d+time '13:00','a'); RAISE EXCEPTION 'non-admin extension succeeded'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $test$;
SELECT set_config('test.admin','yes',false);
DO $test$
DECLARE d date:=(now() AT TIME ZONE 'Asia/Tokyo')::date+1; result jsonb;
BEGIN
 result:=public.admin_extend_reservation('own',0,30,d+time '13:00','a');
 IF result->>'end_time'<>'13:30' OR (result->>'extension_minutes')::int<>30 OR (result->>'extension_fee')::int<>6000 OR (result->>'course_minutes')::int<>60 OR (result->>'total_amount')::int<>18000 THEN RAISE EXCEPTION 'extension wrong'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.public_busy WHERE therapist_id='a' AND end_time='13:30') THEN RAISE EXCEPTION 'extended slot not public'; END IF;
 BEGIN PERFORM public.admin_extend_reservation('own',30,15,d+time '13:30','a'); RAISE EXCEPTION 'hold conflict accepted'; EXCEPTION WHEN raise_exception THEN IF SQLERRM='hold conflict accepted' THEN RAISE; END IF; END;
 BEGIN PERFORM public.admin_extend_reservation('own',0,30,d+time '13:00','a'); RAISE EXCEPTION 'duplicate accepted'; EXCEPTION WHEN raise_exception THEN IF SQLERRM='duplicate accepted' THEN RAISE; END IF; END;
 result:=public.admin_extend_reservation('night',0,30,d+time '23:45','b');
 IF result->>'end_time'<>'00:15' OR (result->>'end_day_offset')::int<>1 THEN RAISE EXCEPTION 'overnight extension wrong'; END IF;
 BEGIN PERFORM public.admin_extend_reservation('night',30,240,d+1+time '00:15','b'); RAISE EXCEPTION 'outside shift accepted'; EXCEPTION WHEN raise_exception THEN IF SQLERRM='outside shift accepted' THEN RAISE; END IF; END;
END $test$;
RESET ROLE;
UPDATE public.reservations SET hold_expires_at=now()-interval '1 minute' WHERE id='next';
SET ROLE authenticated;
DO $test$
DECLARE d date:=(now() AT TIME ZONE 'Asia/Tokyo')::date+1; result jsonb;
BEGIN
 result:=public.admin_extend_reservation('own',30,15,d+time '13:30','a');
 IF result->>'end_time'<>'13:45' OR (result->>'extension_fee')::int<>9000 THEN RAISE EXCEPTION 'cumulative extension wrong'; END IF;
END $test$;
RESET ROLE;
DO $test$ BEGIN
 BEGIN UPDATE public.reservations SET end_time='13:00' WHERE id='own'; RAISE EXCEPTION 'normal edit silently removed extension'; EXCEPTION WHEN raise_exception THEN IF SQLERRM='normal edit silently removed extension' THEN RAISE; END IF; END;
 BEGIN UPDATE public.reservations SET extension_minutes=0,extension_fee=0 WHERE id='own'; RAISE EXCEPTION 'extension erased'; EXCEPTION WHEN raise_exception THEN IF SQLERRM='extension erased' THEN RAISE; END IF; END;
 UPDATE public.reservations SET price_finalized_at=now() WHERE id='own';
END $test$;
SET ROLE authenticated;
DO $test$
DECLARE d date:=(now() AT TIME ZONE 'Asia/Tokyo')::date+1;
BEGIN
 BEGIN PERFORM public.admin_extend_reservation('own',45,15,d+time '13:45','a'); RAISE EXCEPTION 'finalized extension accepted'; EXCEPTION WHEN raise_exception THEN IF SQLERRM='finalized extension accepted' THEN RAISE; END IF; END;
END $test$;
RESET ROLE;
\echo Synthetic extension, hold conflict, overnight and role checks passed
