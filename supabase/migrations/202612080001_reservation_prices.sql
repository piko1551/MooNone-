-- 既存の予約テーブルと予約RPCがある環境に適用する。
-- 空き枠・二重予約の判定を維持するため、従来のRPC本体は置き換えない。
begin;

alter table public.reservations
  add column if not exists course_amount integer,
  add column if not exists nomination_type text,
  add column if not exists nomination_fee integer,
  add column if not exists oil_fee integer,
  add column if not exists extension_minutes integer,
  add column if not exists extension_fee integer,
  add column if not exists additional_fee integer,
  add column if not exists final_amount bigint,
  add column if not exists price_finalized_at timestamptz;

do $$
begin
  if not exists (
    select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname = 'create_hold'
      and p.proargnames @> array['p_therapist_id', 'p_work_date', 'p_start_time', 'p_course_minutes']
      and not ('p_course_amount' = any(p.proargnames))
  ) or not exists (
    select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname = 'admin_save_reservation'
      and p.proargnames @> array['p_reservation_id', 'p_therapist_id', 'p_work_date',
        'p_start_time', 'p_course_minutes', 'p_customer_name', 'p_customer_phone', 'p_oil_type']
  ) then
    raise exception '既存の予約RPCの引数を確認してください。';
  end if;
end;
$$;

create or replace function public.reservation_price_quote(
  minutes integer, nomination text, oil text
) returns jsonb
language plpgsql immutable set search_path = ''
as $$
declare
  course integer := case minutes
    when 60 then 16000 when 70 then 18000 when 90 then 22000
    when 120 then 27000 when 150 then 32000 end;
  oil_price integer := case oil
    when 'ノーマルオイル' then 0 when 'ディープオイル' then 2000 when '極みオイル' then 3000 end;
  nomination_price constant integer := 2000;
begin
  if course is null or nomination is distinct from '本指名' or oil_price is null then
    raise exception 'コース・指名・オイルの選択内容が無効です。' using errcode = '22023';
  end if;
  return jsonb_build_object(
    'course_amount', course, 'nomination_type', nomination, 'nomination_fee', nomination_price,
    'oil_type', oil, 'oil_fee', oil_price, 'total_amount', course + nomination_price + oil_price
  );
end;
$$;

-- 既存RPCの戻り値の型に依存せず、実際に書き込む予約行へ同じトランザクションで料金を保存する。
-- 旧クライアントの呼び出しや他の予約行には、料金付きRPCの情報を適用しない。
create or replace function public.apply_reservation_price()
returns trigger
language plpgsql set search_path = ''
as $$
declare
  request jsonb := nullif(current_setting('moonone.reservation_price_request', true), '')::jsonb;
  price jsonb;
begin
  if tg_when = 'BEFORE' and tg_op = 'UPDATE' then
    if old.price_finalized_at is not null and
       (to_jsonb(old) - 'updated_at') is distinct from (to_jsonb(new) - 'updated_at') then
      raise exception '金額を確定した予約は変更できません。';
    end if;
  end if;

  if request is null or new.status::text is distinct from request->>'status'
    or new.therapist_id::text is distinct from request->>'therapist_id'
    or new.work_date is distinct from (request->>'work_date')::date
    or new.start_time::time is distinct from (request->>'start_time')::time
    or new.course_minutes is distinct from (request->>'course_minutes')::integer
    or (request->>'id' is not null and new.id::text is distinct from request->>'id') then
    return new;
  end if;
  if tg_when = 'AFTER' then
    if nullif(current_setting('moonone.reservation_price_result', true), '') is not null then
      raise exception '料金を登録する予約を1件に特定できません。';
    end if;
    perform set_config('moonone.reservation_price_result', to_jsonb(new)::text, true);
    return null;
  end if;

  price := request->'price';
  if tg_op = 'UPDATE' then
    -- コースやオプションを変更していない予約は、予約時の確定済み内訳を維持する。
    if old.course_minutes = new.course_minutes and old.nomination_type = price->>'nomination_type'
      and old.oil_type = price->>'oil_type' and old.course_amount is not null
      and old.nomination_fee is not null and old.oil_fee is not null and old.total_amount is not null then
      price := to_jsonb(old);
    end if;
  end if;

  new.course_amount := (price->>'course_amount')::integer;
  new.nomination_type := price->>'nomination_type';
  new.nomination_fee := (price->>'nomination_fee')::integer;
  new.oil_type := price->>'oil_type';
  new.oil_fee := (price->>'oil_fee')::integer;
  new.total_amount := (price->>'total_amount')::integer;
  return new;
end;
$$;

drop trigger if exists moonone_reservation_price on public.reservations;
create trigger moonone_reservation_price
before insert or update on public.reservations
for each row execute function public.apply_reservation_price();

drop trigger if exists moonone_capture_reservation_price on public.reservations;
create trigger moonone_capture_reservation_price
after insert or update on public.reservations
for each row execute function public.apply_reservation_price();

-- 必須の料金引数を持つオーバーロード。既存の4引数版は引き続き利用できる。
create or replace function public.create_hold(
  p_therapist_id text, p_work_date date, p_start_time time, p_course_minutes integer,
  p_course_amount integer, p_nomination_type text, p_nomination_fee integer,
  p_oil_type text, p_oil_fee integer, p_total_amount integer
) returns jsonb
language plpgsql set search_path = ''
as $$
declare
  price jsonb := public.reservation_price_quote(p_course_minutes, p_nomination_type, p_oil_type);
  saved jsonb;
begin
  if p_course_amount is distinct from (price->>'course_amount')::integer
    or p_nomination_fee is distinct from (price->>'nomination_fee')::integer
    or p_oil_fee is distinct from (price->>'oil_fee')::integer
    or p_total_amount is distinct from (price->>'total_amount')::integer then
    raise exception '料金が変更されました。再読み込みしてから予約してください。' using errcode = '22023';
  end if;
  perform set_config('moonone.reservation_price_result', '', true);
  perform set_config('moonone.reservation_price_request', jsonb_build_object(
    'status', 'hold', 'therapist_id', p_therapist_id, 'work_date', p_work_date,
    'start_time', p_start_time, 'course_minutes', p_course_minutes, 'price', price
  )::text, true);

  -- 引用済みリテラルから旧RPCの引数型（time/textなど）に解決する。
  execute format('select public.create_hold(p_therapist_id => %L, p_work_date => %L,
    p_start_time => %L, p_course_minutes => %L)', p_therapist_id, p_work_date, to_char(p_start_time, 'HH24:MI'), p_course_minutes);
  saved := nullif(current_setting('moonone.reservation_price_result', true), '')::jsonb;
  perform set_config('moonone.reservation_price_request', '', true);
  perform set_config('moonone.reservation_price_result', '', true);
  if saved is null then
    raise exception '仮押さえの保存を確認できませんでした。';
  end if;
  -- 公開RPCは顧客情報を返さず、保存済みの料金内訳と参照IDだけを返す。
  return jsonb_build_object(
    'id', saved->>'id', 'course_amount', saved->'course_amount',
    'nomination_type', saved->'nomination_type', 'nomination_fee', saved->'nomination_fee',
    'oil_type', saved->'oil_type', 'oil_fee', saved->'oil_fee', 'total_amount', saved->'total_amount'
  );
end;
$$;

create or replace function public.admin_save_priced_reservation(
  p_reservation_id text, p_therapist_id text, p_work_date date, p_start_time time,
  p_course_minutes integer, p_customer_name text, p_customer_phone text,
  p_oil_type text, p_nomination_type text
) returns jsonb
language plpgsql set search_path = ''
as $$
declare
  price jsonb;
  saved jsonb;
begin
  if public.is_admin() is not true then
    raise exception '管理者権限が必要です。' using errcode = '42501';
  end if;
  price := public.reservation_price_quote(p_course_minutes, p_nomination_type, p_oil_type);
  perform set_config('moonone.reservation_price_result', '', true);
  perform set_config('moonone.reservation_price_request', jsonb_build_object(
    'status', 'confirmed', 'id', p_reservation_id, 'therapist_id', p_therapist_id,
    'work_date', p_work_date, 'start_time', p_start_time, 'course_minutes', p_course_minutes, 'price', price
  )::text, true);

  execute format('select public.admin_save_reservation(p_reservation_id => %L,
    p_therapist_id => %L, p_work_date => %L, p_start_time => %L, p_course_minutes => %L,
    p_customer_name => %L, p_customer_phone => %L, p_oil_type => %L)',
    p_reservation_id, p_therapist_id, p_work_date, to_char(p_start_time, 'HH24:MI'), p_course_minutes,
    p_customer_name, p_customer_phone, p_oil_type);
  saved := nullif(current_setting('moonone.reservation_price_result', true), '')::jsonb;
  perform set_config('moonone.reservation_price_request', '', true);
  perform set_config('moonone.reservation_price_result', '', true);
  if saved is null then
    raise exception '確定した予約の保存を確認できませんでした。';
  end if;
  return saved;
end;
$$;

create or replace function public.admin_finalize_reservation_price(
  p_reservation_id text, p_expected_total bigint, p_extension_minutes integer,
  p_extension_fee integer, p_additional_fee integer
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  saved public.reservations;
begin
  if public.is_admin() is not true then
    raise exception '管理者権限が必要です。' using errcode = '42501';
  end if;
  if p_extension_minutes is null or p_extension_minutes < 0
    or p_extension_fee is null or p_extension_fee < 0
    or p_additional_fee is null or p_additional_fee < 0 or p_expected_total is null
    or (p_extension_minutes = 0 and p_extension_fee > 0) then
    raise exception '延長時間と追加料金を確認してください。' using errcode = '22023';
  end if;

  update public.reservations r
  set extension_minutes = p_extension_minutes,
      extension_fee = p_extension_fee,
      additional_fee = p_additional_fee,
      final_amount = r.total_amount::bigint + p_extension_fee + p_additional_fee,
      price_finalized_at = statement_timestamp()
  where r.id::text = p_reservation_id and r.status = 'confirmed'
    and r.price_finalized_at is null and r.total_amount = p_expected_total
    and ((r.work_date + coalesce(r.end_day_offset, 0) + r.end_time::time) at time zone 'Asia/Tokyo')
      <= statement_timestamp()
  returning r.* into saved;
  if not found then
    raise exception '終了時刻、予約金額、または確定状況が変わりました。予約一覧を更新してください。';
  end if;
  return to_jsonb(saved);
end;
$$;

revoke all on function public.reservation_price_quote(integer,text,text) from public;
grant execute on function public.reservation_price_quote(integer,text,text) to anon, authenticated;
revoke all on function public.apply_reservation_price() from public, anon, authenticated;
revoke all on function public.create_hold(text,date,time,integer,integer,text,integer,text,integer,integer) from public;
grant execute on function public.create_hold(text,date,time,integer,integer,text,integer,text,integer,integer) to anon, authenticated;
revoke all on function public.admin_save_priced_reservation(text,text,date,time,integer,text,text,text,text) from public, anon;
grant execute on function public.admin_save_priced_reservation(text,text,date,time,integer,text,text,text,text) to authenticated;
revoke all on function public.admin_finalize_reservation_price(text,bigint,integer,integer,integer) from public, anon;
grant execute on function public.admin_finalize_reservation_price(text,bigint,integer,integer,integer) to authenticated;

notify pgrst, 'reload schema';
commit;
