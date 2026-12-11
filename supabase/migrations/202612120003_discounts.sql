begin;
alter table public.coupons add column if not exists discount_amount integer check (discount_amount >= 0);
alter table public.reservations add column if not exists discount_amount integer not null default 0 check (discount_amount >= 0), add column if not exists discount_reason text;
create or replace function public.admin_finalize_reservation_price(
  p_reservation_id text, p_expected_total bigint, p_extension_minutes integer,
  p_extension_fee integer, p_additional_fee integer, p_discount_amount integer, p_discount_reason text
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
    or p_discount_amount is null or p_discount_amount < 0 or p_discount_amount > p_expected_total + p_extension_fee + p_additional_fee
    or (p_extension_minutes = 0 and p_extension_fee > 0) then
    raise exception '延長時間と追加料金を確認してください。' using errcode = '22023';
  end if;

  update public.reservations r
  set extension_minutes = p_extension_minutes,
      extension_fee = p_extension_fee,
      additional_fee = p_additional_fee,
      discount_amount = p_discount_amount,
      discount_reason = coalesce(p_discount_reason,''),
      final_amount = r.total_amount::bigint + p_extension_fee + p_additional_fee - p_discount_amount,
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


revoke all on function public.admin_finalize_reservation_price(text,bigint,integer,integer,integer,integer,text) from public, anon;
grant execute on function public.admin_finalize_reservation_price(text,bigint,integer,integer,integer,integer,text) to authenticated;
notify pgrst, 'reload schema';
commit;
