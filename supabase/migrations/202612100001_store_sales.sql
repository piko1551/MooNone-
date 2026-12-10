begin;

-- 予約と報酬の削除に連動しない、予約1件につき1行の確定売上。
create table public.store_sales (
  reservation_id text primary key,
  therapist_id text not null,
  service_date date not null,
  gross_amount bigint not null check (gross_amount >= 0),
  reward_amount bigint not null check (reward_amount >= 0),
  store_amount bigint generated always as (gross_amount - reward_amount) stored,
  confirmed_at timestamptz not null
);

alter table public.store_sales enable row level security;
revoke all on public.store_sales from public, anon, authenticated;
grant select on public.store_sales to authenticated;
create policy "管理者は確定売上を閲覧できる" on public.store_sales
  for select to authenticated using ((select public.is_admin()));

create function public.record_store_sale()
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
     booking.work_date + coalesce(booking.start_day_offset, 0), booking.final_amount,
     new.reward_amount, coalesce(new.confirmed_at, statement_timestamp()));
  return new;
end;
$$;
revoke all on function public.record_store_sale() from public, anon, authenticated;

create trigger reward_records_confirm_store_sale
after insert on public.reward_records
for each row execute function public.record_store_sale();

-- 最終支払額が確定済みの過去分も、報酬削除マーカーにかかわらず取り込む。
-- 同じ予約に複数の報酬履歴がある場合は最初の確定記録を採用する。
insert into public.store_sales
  (reservation_id, therapist_id, service_date, gross_amount, reward_amount, confirmed_at)
select distinct on (r.id)
  r.id::text, r.therapist_id::text, r.work_date + coalesce(r.start_day_offset, 0),
  r.final_amount, p.reward_amount, coalesce(p.confirmed_at, statement_timestamp())
from public.reward_records p
join public.reservations r on r.id::text = p.reservation_id::text
where r.price_finalized_at is not null and r.final_amount is not null
  and r.final_amount >= 0 and p.reward_amount >= 0
order by r.id, p.confirmed_at nulls last, p.id;

notify pgrst, 'reload schema';
commit;
