\set ON_ERROR_STOP on
CREATE ROLE anon NOLOGIN;
CREATE ROLE authenticated NOLOGIN;
CREATE TABLE public.therapists(id text PRIMARY KEY,name text NOT NULL,active boolean NOT NULL);
CREATE TABLE public.schedule(id text PRIMARY KEY DEFAULT gen_random_uuid()::text,therapist_id text NOT NULL REFERENCES public.therapists(id),work_date date NOT NULL,start_time text NOT NULL,end_time text NOT NULL);
CREATE UNIQUE INDEX schedule_therapist_work_date_unique ON public.schedule(therapist_id,work_date);
CREATE TABLE public.reservations(id text PRIMARY KEY DEFAULT gen_random_uuid()::text,therapist_id text,work_date date,start_time text,end_time text,start_day_offset integer DEFAULT 0,end_day_offset integer DEFAULT 0,status text,hold_expires_at timestamptz);
CREATE FUNCTION public.is_admin() RETURNS boolean LANGUAGE sql AS $admin$ SELECT coalesce(current_setting('test.admin',true),'')='yes' $admin$;
\ir existing-overlap.sql
\ir cast-shift.sql
INSERT INTO public.therapists VALUES ('a','Cast A',true),('b','Cast B',true);
SET ROLE authenticated;
DO $test$ BEGIN
 BEGIN PERFORM public.admin_issue_cast_shift_link('a'); RAISE EXCEPTION 'ordinary user got token'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $test$;
SELECT set_config('test.admin','yes',false);
SELECT public.admin_issue_cast_shift_link('a') AS token_a \gset
SELECT public.admin_issue_cast_shift_link('b') AS token_b \gset
RESET ROLE;
SELECT set_config('test.token_a',:'token_a',false),set_config('test.token_b',:'token_b',false);
SET ROLE anon;
DO $test$
DECLARE a text:=current_setting('test.token_a'); b text:=current_setting('test.token_b'); d date:=(clock_timestamp() AT TIME ZONE 'Asia/Tokyo')::date+2; s jsonb; other jsonb;
BEGIN
 IF has_function_privilege('anon','public.cast_shift_identity(text)','EXECUTE') OR has_function_privilege('anon','public.admin_issue_cast_shift_link(text)','EXECUTE') OR has_table_privilege('anon','public.cast_shift_access','SELECT') THEN RAISE EXCEPTION 'permissions exposed'; END IF;
 IF public.cast_shift_summary(a)->>'name'<>'Cast A' THEN RAISE EXCEPTION 'incorrect identity'; END IF;
 s:=public.cast_shift_save(a,NULL,d,'12:00','18:00');
 IF public.cast_shift_save(a,NULL,d,'12:00','18:00')->>'id'<>s->>'id' THEN RAISE EXCEPTION 'duplicate submit'; END IF;
 other:=public.cast_shift_save(b,NULL,d,'12:00','18:00');
 IF jsonb_array_length(public.cast_shift_summary(a)->'shifts')<>1 THEN RAISE EXCEPTION 'foreign shifts exposed'; END IF;
 BEGIN PERFORM public.cast_shift_delete(a,other->>'id'); RAISE EXCEPTION 'foreign deletion succeeded'; EXCEPTION WHEN raise_exception THEN IF SQLERRM='foreign deletion succeeded' THEN RAISE; END IF; END;
 BEGIN PERFORM public.cast_shift_save(a,other->>'id',d,'15:00','19:00'); RAISE EXCEPTION 'foreign edit succeeded'; EXCEPTION WHEN raise_exception THEN IF SQLERRM='foreign edit succeeded' THEN RAISE; END IF; END;
 BEGIN PERFORM public.cast_shift_save(a,NULL,d,'17:00','20:00'); RAISE EXCEPTION 'overlap accepted'; EXCEPTION WHEN raise_exception THEN IF SQLERRM='overlap accepted' THEN RAISE; END IF; END;
 PERFORM public.cast_shift_save(a,s->>'id',d,'13:00','19:00');
 PERFORM set_config('test.shift_a',s->>'id',false);
 PERFORM public.cast_shift_save(a,NULL,d,'20:00','02:00');
 BEGIN PERFORM public.cast_shift_save(a,NULL,d+1,'01:00','03:00'); RAISE EXCEPTION 'overnight overlap accepted'; EXCEPTION WHEN raise_exception THEN IF SQLERRM='overnight overlap accepted' THEN RAISE; END IF; END;
END $test$;
RESET ROLE;
DO $test$
DECLARE d date:=(clock_timestamp() AT TIME ZONE 'Asia/Tokyo')::date+2;
BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.schedule WHERE id=current_setting('test.shift_a') AND start_time='13:00') THEN RAISE EXCEPTION 'shift was not stored'; END IF;
 INSERT INTO public.reservations(therapist_id,work_date,start_time,end_time,status) VALUES ('a',d,'14:00','15:00','confirmed');
END $test$;
SET ROLE anon;
DO $test$
DECLARE a text:=current_setting('test.token_a'); id text:=current_setting('test.shift_a'); d date:=(clock_timestamp() AT TIME ZONE 'Asia/Tokyo')::date+2;
BEGIN
 IF EXISTS(SELECT 1 FROM jsonb_array_elements(public.cast_shift_summary(a)->'shifts') x WHERE x->>'id'=id AND (x->>'can_edit')::boolean) THEN RAISE EXCEPTION 'booked shift edit enabled'; END IF;
 BEGIN PERFORM public.cast_shift_save(a,id,d,'13:00','20:00'); RAISE EXCEPTION 'booked shift edit succeeded'; EXCEPTION WHEN raise_exception THEN IF SQLERRM='booked shift edit succeeded' THEN RAISE; END IF; END;
 BEGIN PERFORM public.cast_shift_delete(a,id); RAISE EXCEPTION 'booked shift delete succeeded'; EXCEPTION WHEN raise_exception THEN IF SQLERRM='booked shift delete succeeded' THEN RAISE; END IF; END;
END $test$;
RESET ROLE;
SET ROLE authenticated;
SELECT public.admin_issue_cast_shift_link('a') AS new_token \gset
RESET ROLE;
SELECT set_config('test.new_token',:'new_token',false);
SET ROLE anon;
DO $test$ BEGIN
 BEGIN PERFORM public.cast_shift_summary(current_setting('test.token_a')); RAISE EXCEPTION 'old token works'; EXCEPTION WHEN raise_exception THEN IF SQLERRM='old token works' THEN RAISE; END IF; END;
 IF public.cast_shift_summary(current_setting('test.new_token'))->>'name'<>'Cast A' THEN RAISE EXCEPTION 'new token failed'; END IF;
END $test$;
RESET ROLE;
SET ROLE authenticated;
SELECT public.admin_revoke_cast_shift_link('a');
RESET ROLE;
SET ROLE anon;
DO $test$ BEGIN
 BEGIN PERFORM public.cast_shift_summary(current_setting('test.new_token')); RAISE EXCEPTION 'revoked token works'; EXCEPTION WHEN raise_exception THEN IF SQLERRM='revoked token works' THEN RAISE; END IF; END;
END $test$;
RESET ROLE;
\echo Isolated cast shift tests passed
