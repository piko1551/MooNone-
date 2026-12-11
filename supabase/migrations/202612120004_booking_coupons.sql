begin;
alter table public.store_sales add column if not exists discount_amount integer not null default 0, add column if not exists discount_reason text;
create or replace function public.booking_coupons()
returns table(id text,title text,discount_amount integer,start_on date,end_on date)
language sql stable security definer set search_path='' as $$
select c.id::text,c.title,c.discount_amount,c.start_on,c.end_on from public.coupons c where c.active and c.discount_amount>0
$$;
revoke all on function public.booking_coupons() from public;
grant execute on function public.booking_coupons() to anon,authenticated;
create or replace function public.create_coupon_hold(
p_therapist_id text,p_work_date date,p_start_time time,p_course_minutes integer,p_course_amount integer,p_nomination_type text,p_nomination_fee integer,p_oil_type text,p_oil_fee integer,p_total_amount integer,p_coupon_id text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare saved jsonb; d integer:=0; reason text:='';
begin
if coalesce(p_coupon_id,'')<>'' then
select c.discount_amount,c.title into d,reason from public.coupons c where c.id::text=p_coupon_id and c.active and c.discount_amount>0 and (c.start_on is null or c.start_on<=p_work_date) and (c.end_on is null or c.end_on>=p_work_date);
if not found or d>p_total_amount then raise exception 'クーポンを利用できません'; end if;
end if;
saved:=public.create_hold(p_therapist_id,p_work_date,p_start_time,p_course_minutes,p_course_amount,p_nomination_type,p_nomination_fee,p_oil_type,p_oil_fee,p_total_amount);
update public.reservations set discount_amount=d,discount_reason=reason where id::text=saved->>'id';
return saved||jsonb_build_object('discount_amount',d,'discount_reason',reason);
end;
$$;
revoke all on function public.create_coupon_hold(text,date,time,integer,integer,text,integer,text,integer,integer,text) from public;
grant execute on function public.create_coupon_hold(text,date,time,integer,integer,text,integer,text,integer,integer,text) to anon,authenticated;
create or replace function public.record_store_sale()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  booking public.reservations%rowtype;
begin
  select * into booking from public.reservations
  where id::text = new.reservation_id::text
  for update;

  if not found or booking.price_finalized_at is null or booking.final_amount is null then
    raise exception '予約管理でお客様の最終金額を確定してから、報酬を確定してください。';
  end if;

  -- 一意制約により、競合時も後から実行された報酬INSERTごと巻き戻る。
  insert into public.store_sales
    (reservation_id, therapist_id, service_date, gross_amount, reward_amount, confirmed_at, discount_amount, discount_reason)
  values
    (new.reservation_id::text, booking.therapist_id::text,
     booking.work_date, booking.final_amount,
     new.reward_amount, coalesce(new.confirmed_at, statement_timestamp()), booking.discount_amount, booking.discount_reason);
  return new;
end;
$$;

update public.store_sales s set discount_amount=r.discount_amount,discount_reason=r.discount_reason from public.reservations r where s.reservation_id=r.id::text;
notify pgrst,'reload schema';
commit;