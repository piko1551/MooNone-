-- Isolated candidate, apply after booking.sql and notification.sql in a disposable DB only.
BEGIN;
CREATE TABLE public.sms_booking_owner_notice (
 attempt_id uuid PRIMARY KEY REFERENCES public.sms_booking_attempts(id),
 state text NOT NULL CHECK(state IN ('processing','accepted','unknown')),
 send_claim uuid NOT NULL,
 attempted_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 finished_at timestamptz
);
ALTER TABLE public.sms_booking_owner_notice ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.sms_booking_owner_notice FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.sms_booking_claim_owner_notice(p_attempt uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE r public.reservations%ROWTYPE; claim uuid:=gen_random_uuid(); inserted uuid;
BEGIN
 SELECT b.* INTO r FROM public.sms_booking_attempts a
 JOIN public.reservations b ON b.id::text=a.reservation_id
 WHERE a.id=p_attempt AND a.state='confirmed' AND b.status='confirmed'
 AND EXISTS(SELECT 1 FROM public.sms_booking_outbox o WHERE o.attempt_id=a.id AND o.created_at>clock_timestamp()-interval '15 minutes')
 AND ((b.work_date+coalesce(b.start_day_offset,0)+b.start_time::time) AT TIME ZONE 'Asia/Tokyo')>clock_timestamp();
 IF NOT FOUND THEN RETURN NULL; END IF;
 INSERT INTO public.sms_booking_owner_notice(attempt_id,state,send_claim)
 VALUES(p_attempt,'processing',claim) ON CONFLICT(attempt_id) DO NOTHING RETURNING send_claim INTO inserted;
 IF inserted IS NULL THEN RETURN NULL; END IF;
 RETURN jsonb_build_object('send_claim',inserted,'date',to_char(r.work_date+coalesce(r.start_day_offset,0),'YYYY-MM-DD'),
 'time',substring(r.start_time::time::text,1,5),'minutes',r.course_minutes,'amount',r.total_amount-coalesce(r.discount_amount,0));
END
$fn$;

CREATE FUNCTION public.sms_booking_finish_owner_notice(p_attempt uuid,p_claim uuid,p_accepted boolean)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
BEGIN
 IF p_claim IS NULL OR p_accepted IS NULL THEN RAISE EXCEPTION 'Invalid notification result'; END IF;
 UPDATE public.sms_booking_owner_notice SET state=CASE WHEN p_accepted THEN 'accepted' ELSE 'unknown' END, finished_at=clock_timestamp()
 WHERE attempt_id=p_attempt AND state='processing' AND send_claim=p_claim;
 IF NOT FOUND THEN RAISE EXCEPTION 'Notification unavailable'; END IF;
END
$fn$;

REVOKE ALL ON FUNCTION public.sms_booking_claim_owner_notice(uuid),public.sms_booking_finish_owner_notice(uuid,uuid,boolean) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.sms_booking_claim_owner_notice(uuid),public.sms_booking_finish_owner_notice(uuid,uuid,boolean) TO service_role;
NOTIFY pgrst,'reload schema';
COMMIT;
