begin;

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
    (reservation_id, therapist_id, service_date, gross_amount, reward_amount, confirmed_at)
  values
    (new.reservation_id::text, booking.therapist_id::text,
     booking.work_date, booking.final_amount,
     new.reward_amount, coalesce(new.confirmed_at, statement_timestamp()));
  return new;
end;
$$;

update public.store_sales s
set service_date = r.work_date
from public.reservations r
where s.reservation_id = r.id::text
  and s.service_date is distinct from r.work_date;

commit;
