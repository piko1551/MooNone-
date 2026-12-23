\set ON_ERROR_STOP on
CREATE ROLE anon NOLOGIN;
CREATE ROLE authenticated NOLOGIN;
CREATE ROLE service_role NOLOGIN;
CREATE FUNCTION public.is_admin() RETURNS boolean LANGUAGE sql STABLE AS $$ SELECT current_setting('test.is_admin',true)='yes' $$;
CREATE TABLE public.therapists(id text PRIMARY KEY,active boolean,name text NOT NULL);
CREATE TABLE public.schedule(therapist_id text,work_date date,start_time time,end_time time);
CREATE TABLE public.reservations(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),therapist_id text,work_date date,start_time text,end_time text,start_day_offset int DEFAULT 0,end_day_offset int DEFAULT 0,status text,hold_expires_at timestamptz,price_finalized_at timestamptz,customer_name text,customer_phone text,course_minutes int,total_amount int,discount_amount int DEFAULT 0,oil_type text);
INSERT INTO public.therapists VALUES('cast',true,'Synthetic Cast');
INSERT INTO public.schedule SELECT 'cast',((clock_timestamp() AT TIME ZONE 'Asia/Tokyo')::date+2),'12:00','23:00';
CREATE TABLE public.customer_booking_access (
 reservation_id text PRIMARY KEY,token_hash bytea NOT NULL UNIQUE,expires_at timestamptz NOT NULL,
 cancellation_state text NOT NULL DEFAULT 'none' CHECK(cancellation_state IN ('none','pending','approved','rejected')),
 cancellation_requested_at timestamptz,cancellation_reviewed_at timestamptz,last_changed_at timestamptz
);
ALTER TABLE public.customer_booking_access ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.customer_booking_access FROM PUBLIC,anon,authenticated;
CREATE TABLE public.reward_records(reservation_id uuid);
CREATE TABLE public.store_sales(reservation_id uuid);
CREATE FUNCTION public.staged_customer_change_eligible(b public.reservations,a public.customer_booking_access,at_time timestamptz) RETURNS boolean LANGUAGE sql AS $$ SELECT false $$;
CREATE FUNCTION public.create_coupon_hold(p_therapist_id text,p_work_date date,p_start_time time,p_course_minutes int,p_course_amount int,p_nomination_type text,p_nomination_fee int,p_oil_type text,p_oil_fee int,p_total_amount int,p_coupon_id text)
RETURNS jsonb LANGUAGE plpgsql AS $fn$
DECLARE saved public.reservations%ROWTYPE;
BEGIN
 INSERT INTO public.reservations(therapist_id,work_date,start_time,end_time,status,hold_expires_at,course_minutes,total_amount)
 VALUES(p_therapist_id,p_work_date,p_start_time,p_start_time+make_interval(mins=>p_course_minutes),'hold',clock_timestamp()+interval '30 minutes',p_course_minutes,p_total_amount) RETURNING * INTO saved;
 RETURN to_jsonb(saved);
END
$fn$;
