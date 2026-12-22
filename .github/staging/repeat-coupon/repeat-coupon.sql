BEGIN;
ALTER TABLE public.coupons ADD COLUMN IF NOT EXISTS eligibility text NOT NULL DEFAULT 'all' CHECK (eligibility IN ('all','repeat'));
ALTER TABLE public.reservations
 ADD COLUMN IF NOT EXISTS requested_coupon_id text,
 ADD COLUMN IF NOT EXISTS requested_coupon_title text,
 ADD COLUMN IF NOT EXISTS requested_coupon_amount integer CHECK (requested_coupon_amount>0),
 ADD COLUMN IF NOT EXISTS requested_coupon_from date,
 ADD COLUMN IF NOT EXISTS requested_coupon_to date,
 ADD COLUMN IF NOT EXISTS requested_coupon_state text CHECK (requested_coupon_state IN ('pending','approved','rejected'));

-- This contains no public customer lookup; only the confirmation trigger calls it.
CREATE OR REPLACE FUNCTION public.repeat_coupon_phone_key(p_phone text)
RETURNS text LANGUAGE plpgsql IMMUTABLE SET search_path='' AS $phone$
DECLARE raw text; digits text;
BEGIN
 raw:=btrim(translate(coalesce(p_phone,''),'０１２３４５６７８９＋－（）　','0123456789+-() '));
 IF raw !~ '^\+?[0-9()[:space:]-]+$' THEN RETURN NULL; END IF;
 digits:=regexp_replace(raw,'[^0-9]','','g');
 IF left(raw,1)='+' THEN
  IF left(digits,2)<>'81' THEN RETURN NULL; END IF;
  digits:='0'||regexp_replace(substr(digits,3),'^0','');
 END IF;
 IF digits !~ '^0[1-9][0-9]{8,9}$' THEN RETURN NULL; END IF;
 RETURN digits;
END;
$phone$;
REVOKE ALL ON FUNCTION public.repeat_coupon_phone_key(text) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.resolve_repeat_coupon_request()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $resolve$
DECLARE phone_key text; start_at timestamptz; eligible boolean:=false;
BEGIN
 IF NEW.requested_coupon_id IS NULL OR NEW.status<>'confirmed' OR NEW.price_finalized_at IS NOT NULL THEN RETURN NEW; END IF;
 -- Never recalculate merely because an unrelated record field was updated.
 IF TG_OP='UPDATE' AND OLD.status='confirmed' AND OLD.requested_coupon_state IN ('approved','rejected')
  AND NEW.customer_phone IS NOT DISTINCT FROM OLD.customer_phone
  AND NEW.work_date IS NOT DISTINCT FROM OLD.work_date
  AND NEW.start_time IS NOT DISTINCT FROM OLD.start_time
  AND NEW.start_day_offset IS NOT DISTINCT FROM OLD.start_day_offset
  AND NEW.total_amount IS NOT DISTINCT FROM OLD.total_amount
  AND NEW.requested_coupon_id IS NOT DISTINCT FROM OLD.requested_coupon_id THEN RETURN NEW; END IF;
 phone_key:=public.repeat_coupon_phone_key(NEW.customer_phone);
 start_at:=((NEW.work_date+coalesce(NEW.start_day_offset,0)+NEW.start_time::time) AT TIME ZONE 'Asia/Tokyo');
 IF phone_key IS NOT NULL AND NEW.requested_coupon_amount IS NOT NULL
  AND NEW.requested_coupon_amount<=NEW.total_amount
  AND (NEW.requested_coupon_from IS NULL OR NEW.requested_coupon_from<=NEW.work_date)
  AND (NEW.requested_coupon_to IS NULL OR NEW.requested_coupon_to>=NEW.work_date) THEN
  SELECT EXISTS(SELECT 1 FROM public.reservations r
   WHERE r.id<>NEW.id AND r.status='confirmed'
   AND r.price_finalized_at IS NOT NULL AND r.price_finalized_at<=statement_timestamp()
   AND ((r.work_date+coalesce(r.end_day_offset,0)+r.end_time::time) AT TIME ZONE 'Asia/Tokyo')<=LEAST(start_at,statement_timestamp())
   AND public.repeat_coupon_phone_key(r.customer_phone)=phone_key
  ) INTO eligible;
 END IF;
 IF eligible THEN
  NEW.discount_amount:=NEW.requested_coupon_amount;
  NEW.discount_reason:=NEW.requested_coupon_title;
  NEW.requested_coupon_state:='approved';
 ELSE
  NEW.discount_amount:=0;
  NEW.discount_reason:='';
  NEW.requested_coupon_state:='rejected';
 END IF;
 RETURN NEW;
END;
$resolve$;
REVOKE ALL ON FUNCTION public.resolve_repeat_coupon_request() FROM PUBLIC,anon,authenticated;
DROP TRIGGER IF EXISTS zz_resolve_repeat_coupon_request ON public.reservations;
CREATE TRIGGER zz_resolve_repeat_coupon_request BEFORE UPDATE ON public.reservations
FOR EACH ROW EXECUTE FUNCTION public.resolve_repeat_coupon_request();

-- Existing clients only see unconditional coupons. The new client can request a repeat coupon.
CREATE OR REPLACE FUNCTION public.booking_coupons()
RETURNS table(id text,title text,discount_amount integer,start_on date,end_on date)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $old$
 SELECT c.id::text,c.title,c.discount_amount,c.use_start_on,c.use_end_on FROM public.coupons c
 WHERE c.eligibility='all' AND c.active AND c.discount_amount>0
 AND (c.start_on IS NULL OR c.start_on<=(statement_timestamp() AT TIME ZONE 'Asia/Tokyo')::date)
 AND (c.end_on IS NULL OR c.end_on>=(statement_timestamp() AT TIME ZONE 'Asia/Tokyo')::date)
$old$;
CREATE OR REPLACE FUNCTION public.booking_coupons_v2()
RETURNS table(id text,title text,discount_amount integer,start_on date,end_on date,eligibility text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $list$
 SELECT c.id::text,c.title,c.discount_amount,c.use_start_on,c.use_end_on,c.eligibility FROM public.coupons c
 WHERE c.active AND c.discount_amount>0
 AND (c.start_on IS NULL OR c.start_on<=(statement_timestamp() AT TIME ZONE 'Asia/Tokyo')::date)
 AND (c.end_on IS NULL OR c.end_on>=(statement_timestamp() AT TIME ZONE 'Asia/Tokyo')::date)
$list$;
REVOKE ALL ON FUNCTION public.booking_coupons_v2() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.booking_coupons_v2() TO anon,authenticated;

CREATE OR REPLACE FUNCTION public.create_coupon_hold(
p_therapist_id text,p_work_date date,p_start_time time,p_course_minutes integer,p_course_amount integer,p_nomination_type text,p_nomination_fee integer,p_oil_type text,p_oil_fee integer,p_total_amount integer,p_coupon_id text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $hold$
DECLARE saved jsonb; d integer:=0; reason text:=''; c public.coupons%rowtype;
BEGIN
 IF coalesce(p_coupon_id,'')<>'' THEN
  SELECT * INTO c FROM public.coupons x WHERE x.id::text=p_coupon_id AND x.active AND x.discount_amount>0
  AND (x.start_on IS NULL OR x.start_on<=(statement_timestamp() AT TIME ZONE 'Asia/Tokyo')::date)
  AND (x.end_on IS NULL OR x.end_on>=(statement_timestamp() AT TIME ZONE 'Asia/Tokyo')::date)
  AND (x.use_start_on IS NULL OR x.use_start_on<=p_work_date) AND (x.use_end_on IS NULL OR x.use_end_on>=p_work_date);
  IF NOT FOUND OR c.discount_amount>p_total_amount THEN RAISE EXCEPTION 'クーポンを利用できません'; END IF;
 END IF;
 saved:=public.create_hold(p_therapist_id,p_work_date,p_start_time,p_course_minutes,p_course_amount,p_nomination_type,p_nomination_fee,p_oil_type,p_oil_fee,p_total_amount);
 IF c.id IS NOT NULL AND c.discount_amount>(saved->>'total_amount')::integer THEN RAISE EXCEPTION 'クーポンを利用できません'; END IF;
 IF c.id IS NOT NULL AND c.eligibility='repeat' THEN
  UPDATE public.reservations SET requested_coupon_id=c.id::text,requested_coupon_title=c.title,
   requested_coupon_amount=c.discount_amount,requested_coupon_from=c.use_start_on,requested_coupon_to=c.use_end_on,
   requested_coupon_state='pending',discount_amount=0,discount_reason='' WHERE id::text=saved->>'id';
  IF NOT FOUND THEN RAISE EXCEPTION 'クーポン仮適用を保存できません'; END IF;
  RETURN saved||jsonb_build_object('discount_amount',0,'discount_reason','','requested_coupon_amount',c.discount_amount,
   'requested_coupon_title',c.title,'requested_coupon_state','pending');
 END IF;
 IF c.id IS NOT NULL THEN d:=c.discount_amount;reason:=c.title; END IF;
 UPDATE public.reservations SET discount_amount=d,discount_reason=reason WHERE id::text=saved->>'id';
 RETURN saved||jsonb_build_object('discount_amount',d,'discount_reason',reason);
END;
$hold$;
REVOKE ALL ON FUNCTION public.create_coupon_hold(text,date,time,integer,integer,text,integer,text,integer,integer,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.create_coupon_hold(text,date,time,integer,integer,text,integer,text,integer,integer,text) TO anon,authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
