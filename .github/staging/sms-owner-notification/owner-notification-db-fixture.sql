-- Disposable PostgreSQL only. Never use a Supabase production database.
\set ON_ERROR_STOP on
CREATE ROLE anon NOLOGIN;
CREATE ROLE authenticated NOLOGIN;
CREATE ROLE service_role NOLOGIN;
CREATE TABLE public.reservations (
 id uuid PRIMARY KEY,
 status text NOT NULL,
 work_date date NOT NULL,
 start_day_offset integer,
 start_time time NOT NULL,
 course_minutes integer NOT NULL,
 total_amount integer NOT NULL,
 discount_amount integer
);
CREATE TABLE public.sms_booking_attempts (
 id uuid PRIMARY KEY,
 state text NOT NULL,
 reservation_id text UNIQUE
);
CREATE TABLE public.sms_booking_outbox (
 attempt_id uuid PRIMARY KEY REFERENCES public.sms_booking_attempts(id),
 created_at timestamptz NOT NULL
);
INSERT INTO public.reservations
SELECT ('10000000-0000-4000-8000-00000000000'||n)::uuid,
 CASE WHEN n=3 THEN 'cancelled' ELSE 'confirmed' END,
 (clock_timestamp() AT TIME ZONE 'Asia/Tokyo')::date+CASE WHEN n=5 THEN -2 ELSE 2 END,
 CASE WHEN n=1 THEN 1 ELSE 0 END,'01:00',60,16000,2000
FROM generate_series(1,6) n;
INSERT INTO public.sms_booking_attempts
SELECT ('20000000-0000-4000-8000-00000000000'||n)::uuid,
 CASE WHEN n=2 THEN 'waiting' ELSE 'confirmed' END,
 ('10000000-0000-4000-8000-00000000000'||n)
FROM generate_series(1,6) n;
INSERT INTO public.sms_booking_outbox
SELECT id,clock_timestamp()-CASE WHEN right(id::text,1)='4' THEN interval '16 minutes' ELSE interval '1 minute' END
FROM public.sms_booking_attempts;
