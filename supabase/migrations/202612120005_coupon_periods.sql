begin;
alter table public.coupons add column if not exists use_start_on date, add column if not exists use_end_on date;
update public.coupons set use_start_on=start_on,use_end_on=end_on;
alter table public.coupons add constraint coupons_publication_dates_check check(start_on is null or end_on is null or start_on<=end_on), add constraint coupons_usage_dates_check check(use_start_on is null or use_end_on is null or use_start_on<=use_end_on);
create or replace function public.booking_coupons()
returns table(id text,title text,discount_amount integer,start_on date,end_on date)
language sql stable security definer set search_path='' as $$
select c.id::text,c.title,c.discount_amount,c.use_start_on,c.use_end_on from public.coupons c where c.active and c.discount_amount>0 and (c.start_on is null or c.start_on<=(statement_timestamp() at time zone 'Asia/Tokyo')::date) and (c.end_on is null or c.end_on>=(statement_timestamp() at time zone 'Asia/Tokyo')::date)
$$;
revoke all on function public.booking_coupons() from public;
grant execute on function public.booking_coupons() to anon,authenticated;
create or replace function public.create_coupon_hold(
p_therapist_id text,p_work_date date,p_start_time time,p_course_minutes integer,p_course_amount integer,p_nomination_type text,p_nomination_fee integer,p_oil_type text,p_oil_fee integer,p_total_amount integer,p_coupon_id text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare saved jsonb; d integer:=0; reason text:='';
begin
if coalesce(p_coupon_id,'')<>'' then
select c.discount_amount,c.title into d,reason from public.coupons c where c.id::text=p_coupon_id and c.active and c.discount_amount>0 and (c.start_on is null or c.start_on<=(statement_timestamp() at time zone 'Asia/Tokyo')::date) and (c.end_on is null or c.end_on>=(statement_timestamp() at time zone 'Asia/Tokyo')::date) and (c.use_start_on is null or c.use_start_on<=p_work_date) and (c.use_end_on is null or c.use_end_on>=p_work_date);
if not found or d>p_total_amount then raise exception 'クーポンを利用できません'; end if;
end if;
saved:=public.create_hold(p_therapist_id,p_work_date,p_start_time,p_course_minutes,p_course_amount,p_nomination_type,p_nomination_fee,p_oil_type,p_oil_fee,p_total_amount);
update public.reservations set discount_amount=d,discount_reason=reason where id::text=saved->>'id';
return saved||jsonb_build_object('discount_amount',d,'discount_reason',reason);
end;
$$;
revoke all on function public.create_coupon_hold(text,date,time,integer,integer,text,integer,text,integer,integer,text) from public;
grant execute on function public.create_coupon_hold(text,date,time,integer,integer,text,integer,text,integer,integer,text) to anon,authenticated;
notify pgrst,'reload schema';
commit;