\set ON_ERROR_STOP on
\ir ../cast-shift/test-db.sql
CREATE TABLE public.reward_records(id text PRIMARY KEY, reservation_id text, therapist_id text, reward_amount bigint, payout_status text, notes text, confirmed_at timestamptz, paid_at timestamptz);
CREATE TABLE public.store_sales(reservation_id text PRIMARY KEY,therapist_id text,service_date date);
CREATE TABLE public.diary(id text PRIMARY KEY DEFAULT gen_random_uuid()::text,therapist_id text NOT NULL REFERENCES public.therapists(id),posted_at timestamptz NOT NULL DEFAULT now(),title text NOT NULL,body text,photo text,active boolean NOT NULL DEFAULT true);
ALTER TABLE public.diary ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.reward_records ENABLE ROW LEVEL SECURITY;
CREATE VIEW public.public_diary AS SELECT d.id,d.therapist_id,d.posted_at,d.title,d.body,d.photo FROM public.diary d JOIN public.therapists t ON t.id=d.therapist_id WHERE d.active AND t.active;
GRANT SELECT ON public.public_diary TO anon,authenticated;
\ir cast-portal.sql
INSERT INTO public.reward_records VALUES ('own','r1','a',10000,'unpaid','private-notes',now(),NULL),('ownpaid','r2','a',20000,'paid',NULL,now(),now()),('other','r3','b',99999,'unpaid','private-client',now(),NULL),('removed','r4','a',12345,'paid','[MOONone報酬削除済み]',now(),now());
INSERT INTO public.store_sales VALUES ('r1','a',(now() AT TIME ZONE 'Asia/Tokyo')::date),('r2','a',(now() AT TIME ZONE 'Asia/Tokyo')::date);
SET ROLE authenticated;
SELECT public.admin_issue_cast_shift_link('a') AS portal_a \gset
SELECT public.admin_issue_cast_shift_link('b') AS portal_b \gset
RESET ROLE;
SELECT set_config('test.portal_a',:'portal_a',false),set_config('test.portal_b',:'portal_b',false);
SET ROLE anon;
DO $t$
DECLARE a text:=current_setting('test.portal_a'); b text:=current_setting('test.portal_b'); own jsonb; posted jsonb; other jsonb; jpeg text:='data:image/jpeg;base64,/9j/2Q==';
BEGIN
 own:=public.cast_portal_rewards(a);
 IF (own->>'total')::int<>30000 OR (own->>'today_total')::int<>30000 OR (own->>'month_total')::int<>30000 OR (own->>'unpaid')::int<>10000 OR (own->>'paid')::int<>20000 OR jsonb_array_length(own->'records')<>2 OR own::text LIKE '%private%' OR own::text LIKE '%99999%' THEN RAISE EXCEPTION 'incorrect reward disclosure'; END IF;
 IF (public.cast_portal_rewards(b)->>'total')::int<>99999 THEN RAISE EXCEPTION 'incorrect separate account'; END IF;
 IF has_table_privilege('anon','public.reward_records','SELECT') OR has_table_privilege('anon','public.diary','INSERT') THEN RAISE EXCEPTION 'raw grants exposed'; END IF;
 -- A minimal JPEG signature fixture; actual image re-encoding is exercised in UI.
 jpeg:='data:image/jpeg;base64,'||encode(decode('ffd8ff00ffd9','hex'),'base64');
 posted:=public.cast_portal_diary_save(a,NULL,'title A','body A',jpeg);
 IF public.cast_portal_diary_save(a,NULL,'title A','body A',jpeg)<>posted THEN RAISE EXCEPTION 'duplicate posting'; END IF;
 other:=public.cast_portal_diary_save(b,NULL,'title B','body B',jpeg);
 IF jsonb_array_length(public.cast_portal_diary_list(a,0))<>1 OR public.cast_portal_diary_list(a,0)::text LIKE '%title B%' THEN RAISE EXCEPTION 'foreign diary exposed'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.public_diary WHERE id=posted->>'id' AND therapist_id='a' AND photo=jpeg) THEN RAISE EXCEPTION 'not published'; END IF;
 BEGIN PERFORM public.cast_portal_diary_save(a,other->>'id','override','bad',NULL); RAISE EXCEPTION 'foreign edit succeeded'; EXCEPTION WHEN raise_exception THEN IF SQLERRM='foreign edit succeeded' THEN RAISE; END IF; END;
 BEGIN PERFORM public.cast_portal_diary_hide(a,other->>'id'); RAISE EXCEPTION 'foreign hide succeeded'; EXCEPTION WHEN raise_exception THEN IF SQLERRM='foreign hide succeeded' THEN RAISE; END IF; END;
 BEGIN PERFORM public.cast_portal_diary_save(a,NULL,'bad','bad','data:image/svg+xml;base64,AAAA'); RAISE EXCEPTION 'bad image accepted'; EXCEPTION WHEN raise_exception THEN IF SQLERRM='bad image accepted' THEN RAISE; END IF; END;
 PERFORM public.cast_portal_diary_save(a,posted->>'id','updated','body A',NULL);
 IF NOT EXISTS(SELECT 1 FROM public.public_diary WHERE id=posted->>'id' AND title='updated' AND photo=jpeg) THEN RAISE EXCEPTION 'edit lost photo'; END IF;
 PERFORM public.cast_portal_diary_hide(a,posted->>'id');
 IF EXISTS(SELECT 1 FROM public.public_diary WHERE id=posted->>'id') THEN RAISE EXCEPTION 'hide failed'; END IF;
 BEGIN PERFORM public.cast_portal_diary_save(a,posted->>'id','restore','bad',NULL); RAISE EXCEPTION 'hidden diary restored'; EXCEPTION WHEN raise_exception THEN IF SQLERRM='hidden diary restored' THEN RAISE; END IF; END;
END;
$t$;
RESET ROLE;
SET ROLE authenticated;
SELECT public.admin_revoke_cast_shift_link('a');
RESET ROLE;
SET ROLE anon;
DO $t$ BEGIN
 BEGIN PERFORM public.cast_portal_rewards(current_setting('test.portal_a')); RAISE EXCEPTION 'revoked reward access'; EXCEPTION WHEN raise_exception THEN IF SQLERRM='revoked reward access' THEN RAISE; END IF; END;
 BEGIN PERFORM public.cast_portal_diary_list(current_setting('test.portal_a'),0); RAISE EXCEPTION 'revoked diary access'; EXCEPTION WHEN raise_exception THEN IF SQLERRM='revoked diary access' THEN RAISE; END IF; END;
END $t$;
RESET ROLE;
\echo Isolated cast portal ownership and publication checks passed
