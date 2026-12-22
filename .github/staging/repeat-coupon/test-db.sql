\set ON_ERROR_STOP on
CREATE ROLE anon NOLOGIN;
CREATE ROLE authenticated NOLOGIN;
CREATE TABLE public.coupons(id text PRIMARY KEY,title text NOT NULL,discount_amount integer,active boolean DEFAULT true,start_on date,end_on date,use_start_on date,use_end_on date);
CREATE TABLE public.reservations(id text PRIMARY KEY,work_date date,start_time text,end_time text,start_day_offset integer DEFAULT 0,end_day_offset integer DEFAULT 0,status text NOT NULL,customer_phone text,price_finalized_at timestamptz,total_amount integer,discount_amount integer NOT NULL DEFAULT 0,discount_reason text);
CREATE SEQUENCE public.test_hold_id;
CREATE FUNCTION public.create_hold(text,date,time,integer,integer,text,integer,text,integer,integer) RETURNS jsonb LANGUAGE plpgsql AS $stub$
DECLARE k text;
BEGIN
 INSERT INTO public.reservations(id,work_date,start_time,end_time,status,total_amount) VALUES ('hold-'||nextval('public.test_hold_id'),$2,$3::text,($3+interval '1 hour')::text,'hold',$10) RETURNING id INTO k;
 RETURN jsonb_build_object('id',k,'total_amount',$10);
END;
$stub$;
\ir repeat-coupon.sql
INSERT INTO public.coupons(id,title,discount_amount,eligibility) VALUES ('all','全員割引',500,'all'),('repeat','リピート割引',1000,'repeat');
INSERT INTO public.reservations(id,work_date,start_time,end_time,status,customer_phone,price_finalized_at,total_amount)
 VALUES ('past',current_date-7,'12:00','13:00','confirmed','090-1234-5678',now()-interval '6 days',14000),
 ('cancelled',current_date-7,'12:00','13:00','cancelled','08000000000',now()-interval '6 days',14000),
 ('hold-old',current_date-7,'12:00','13:00','hold','08000000000',NULL,14000),
 ('future',current_date+5,'12:00','13:00','confirmed','08000000000',NULL,14000),
 ('unsettled',current_date-7,'12:00','13:00','confirmed','08000000000',NULL,14000);
SET ROLE anon;
SELECT public.create_coupon_hold('t',current_date+1,'12:00',60,12000,'本指名',2000,'ノーマルオイル',0,14000,'repeat') AS repeat_hold \gset
SELECT public.create_coupon_hold('t',current_date+2,'12:00',60,12000,'本指名',2000,'ノーマルオイル',0,14000,'repeat') AS new_hold \gset
SELECT public.create_coupon_hold('t',current_date+3,'12:00',60,12000,'本指名',2000,'ノーマルオイル',0,14000,'all') AS regular_hold \gset
DO $test$
BEGIN
 IF (SELECT count(*) FROM public.booking_coupons())<>1 OR (SELECT count(*) FROM public.booking_coupons_v2())<>2 THEN RAISE EXCEPTION 'list compatibility'; END IF;
 IF has_function_privilege('anon','public.repeat_coupon_phone_key(text)','EXECUTE') OR has_function_privilege('anon','public.resolve_repeat_coupon_request()','EXECUTE') THEN RAISE EXCEPTION 'private helper exposed'; END IF;
END;
$test$;
RESET ROLE;
DO $test$
BEGIN
 IF (SELECT count(*) FROM public.reservations WHERE id IN ('hold-1','hold-2') AND discount_amount=0 AND requested_coupon_state='pending' AND requested_coupon_amount=1000)<>2 THEN RAISE EXCEPTION 'conditional hold not pending'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.reservations WHERE id='hold-3' AND discount_amount=500 AND requested_coupon_state IS NULL) THEN RAISE EXCEPTION 'unconditional hold broken'; END IF;
END;
$test$;
UPDATE public.reservations SET customer_phone='+81 90 1234 5678',status='confirmed' WHERE id='hold-1';
UPDATE public.reservations SET customer_phone='08000000000',status='confirmed' WHERE id='hold-2';
DO $test$
BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.reservations WHERE id='hold-1' AND discount_amount=1000 AND requested_coupon_state='approved') THEN RAISE EXCEPTION 'repeat not approved'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.reservations WHERE id='hold-2' AND discount_amount=0 AND requested_coupon_state='rejected') THEN RAISE EXCEPTION 'new customer got discount'; END IF;
END;
$test$;
UPDATE public.reservations SET customer_phone='08000000000' WHERE id='hold-1';
DO $test$
BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.reservations WHERE id='hold-1' AND discount_amount=0 AND requested_coupon_state='rejected') THEN RAISE EXCEPTION 'changed phone not revalidated'; END IF;
END;
$test$;
UPDATE public.reservations SET customer_phone='０９０１２３４５６７８' WHERE id='hold-1';
DO $test$
BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.reservations WHERE id='hold-1' AND discount_amount=1000 AND requested_coupon_state='approved') THEN RAISE EXCEPTION 'fullwidth phone mismatch'; END IF;
END;
$test$;
UPDATE public.reservations SET discount_amount=800,discount_reason='manual',price_finalized_at=now() WHERE id='hold-1';
DO $test$
BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.reservations WHERE id='hold-1' AND discount_amount=800 AND discount_reason='manual') THEN RAISE EXCEPTION 'final price overwritten'; END IF;
 RAISE NOTICE 'Isolated coupon tests passed';
END;
$test$;
