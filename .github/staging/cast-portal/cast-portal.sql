BEGIN;
CREATE FUNCTION public.cast_portal_rewards(p_token text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE cast_id text; today date; result jsonb;
BEGIN
 cast_id:=public.cast_shift_identity(p_token);
 today:=(statement_timestamp() AT TIME ZONE 'Asia/Tokyo')::date;
 WITH own AS (
 SELECT p.id::text AS id,coalesce(s.service_date,(p.confirmed_at AT TIME ZONE 'Asia/Tokyo')::date) AS service_date,
 p.reward_amount AS amount,p.payout_status AS status,p.confirmed_at,p.paid_at
 FROM public.reward_records p LEFT JOIN public.store_sales s ON s.reservation_id=p.reservation_id::text AND s.therapist_id=cast_id
 WHERE p.therapist_id::text=cast_id AND position('[MOONone報酬削除済み]' IN coalesce(p.notes,''))=0
 )
 SELECT jsonb_build_object('today',today,'today_total',coalesce(sum(amount) FILTER(WHERE service_date=today),0),
 'month_total',coalesce(sum(amount) FILTER(WHERE date_trunc('month',service_date)=date_trunc('month',today)),0),
 'total',coalesce(sum(amount),0),'paid',coalesce(sum(amount) FILTER(WHERE status='paid'),0),
 'unpaid',coalesce(sum(amount) FILTER(WHERE status='unpaid'),0),
 'records',coalesce((SELECT jsonb_agg(to_jsonb(r) ORDER BY r.service_date DESC,r.confirmed_at DESC,r.id DESC)
 FROM (SELECT service_date,amount,status,confirmed_at,paid_at,id FROM own ORDER BY service_date DESC,confirmed_at DESC,id DESC LIMIT 100) r),'[]'::jsonb))
 INTO result FROM own;
 RETURN result;
END;
$fn$;
CREATE FUNCTION public.cast_portal_diary_list(p_token text,p_offset integer DEFAULT 0)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE cast_id text;
BEGIN
 cast_id:=public.cast_shift_identity(p_token);
 IF p_offset IS NULL OR p_offset<0 THEN RAISE EXCEPTION '表示位置が無効です'; END IF;
 RETURN coalesce((SELECT jsonb_agg(to_jsonb(r) ORDER BY r.posted_at DESC,r.id DESC)
 FROM (SELECT id,posted_at,title,body,(photo IS NOT NULL AND photo<>'') AS has_photo
 FROM public.diary WHERE therapist_id=cast_id AND active ORDER BY posted_at DESC,id DESC LIMIT 21 OFFSET p_offset) r),'[]'::jsonb);
END;
$fn$;
CREATE FUNCTION public.cast_portal_diary_save(p_token text,p_id text,p_title text,p_body text,p_photo text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE cast_id text; saved_id text; decoded bytea; image_prefix constant text:='data:image/jpeg;base64,';
BEGIN
 cast_id:=public.cast_shift_identity(p_token);
 IF p_title IS NULL OR btrim(p_title)='' OR char_length(p_title)>100 OR p_body IS NULL OR btrim(p_body)='' OR char_length(p_body)>2000 THEN RAISE EXCEPTION 'タイトル100文字・本文2000文字以内で入力してください'; END IF;
 IF p_photo IS NOT NULL THEN
  IF length(p_photo)>204823 OR left(p_photo,length(image_prefix))<>image_prefix OR substring(p_photo FROM length(image_prefix)+1) !~ '^[A-Za-z0-9+/]+={0,2}$' THEN RAISE EXCEPTION '写真は圧縮JPEG形式で150KB以内にしてください'; END IF;
  BEGIN decoded:=decode(substring(p_photo FROM length(image_prefix)+1),'base64'); EXCEPTION WHEN OTHERS THEN RAISE EXCEPTION '写真を読み込めません'; END;
  IF octet_length(decoded)<4 OR octet_length(decoded)>153600 OR substring(decoded FROM 1 FOR 3)<>decode('ffd8ff','hex') OR substring(decoded FROM octet_length(decoded)-1 FOR 2)<>decode('ffd9','hex') THEN RAISE EXCEPTION '写真を読み込めません'; END IF;
 END IF;
 IF p_id IS NULL THEN
  IF p_photo IS NULL THEN RAISE EXCEPTION '写真を選択してください'; END IF;
  -- Prevent accidental rapid duplicate posts; token row lock serializes own requests.
  SELECT id INTO saved_id FROM public.diary WHERE therapist_id=cast_id AND active AND title=btrim(p_title) AND body=btrim(p_body) AND photo=p_photo AND posted_at>clock_timestamp()-interval '10 minutes' ORDER BY posted_at DESC LIMIT 1;
  IF saved_id IS NULL THEN
   INSERT INTO public.diary(therapist_id,posted_at,title,body,photo,active)
   VALUES(cast_id,clock_timestamp(),btrim(p_title),btrim(p_body),p_photo,true) RETURNING id INTO saved_id;
  END IF;
 ELSE
  UPDATE public.diary SET title=btrim(p_title),body=btrim(p_body),photo=coalesce(p_photo,photo)
  WHERE id=p_id AND therapist_id=cast_id AND active RETURNING id INTO saved_id;
  IF saved_id IS NULL THEN RAISE EXCEPTION '日記が見つかりません'; END IF;
 END IF;
 RETURN jsonb_build_object('id',saved_id);
END;
$fn$;
CREATE FUNCTION public.cast_portal_diary_hide(p_token text,p_id text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $fn$
DECLARE cast_id text;
BEGIN
 cast_id:=public.cast_shift_identity(p_token);
 UPDATE public.diary SET active=false WHERE id=p_id AND therapist_id=cast_id AND active;
 IF NOT FOUND THEN RAISE EXCEPTION '日記が見つかりません'; END IF;
 RETURN true;
END;
$fn$;
REVOKE ALL ON FUNCTION public.cast_portal_rewards(text),public.cast_portal_diary_list(text,integer),public.cast_portal_diary_save(text,text,text,text,text),public.cast_portal_diary_hide(text,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.cast_portal_rewards(text),public.cast_portal_diary_list(text,integer),public.cast_portal_diary_save(text,text,text,text,text),public.cast_portal_diary_hide(text,text) TO anon,authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
