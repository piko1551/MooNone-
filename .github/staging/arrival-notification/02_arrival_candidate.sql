-- Candidate only; deploy exclusively to the approved isolated test project.
-- No SMS, price, token-issuance or booking confirmation changes.
create schema moonone_arrival_private;
revoke all on schema moonone_arrival_private from public,anon,authenticated;
grant usage on schema moonone_arrival_private to anon,authenticated;
create table moonone_arrival_private.events (
 reservation_id text primary key references public.reservations(id) on delete cascade,
 arrival_id uuid not null unique default gen_random_uuid(),
 arrived_at timestamptz not null default clock_timestamp(),
 acknowledged_at timestamptz,
 acknowledged_by text,
 check ((acknowledged_at is null) = (acknowledged_by is null))
);
alter table moonone_arrival_private.events enable row level security;
revoke all on moonone_arrival_private.events from public,anon,authenticated;

-- Existing customer link is the authority, never any caller-supplied reservation/cast ID.
create function moonone_arrival_private.customer_state(p_token text,p_submit boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare a public.customer_booking_access%rowtype; b public.reservations%rowtype;
 e moonone_arrival_private.events%rowtype; begins timestamptz; ends timestamptz; at_time timestamptz; eligible boolean;
begin
 if p_token is null or p_token !~ '^[0-9a-f]{64}$' then raise exception 'Booking link unavailable'; end if;
 select * into a from public.customer_booking_access where token_hash=sha256(convert_to(p_token,'UTF8')) and expires_at>clock_timestamp() for update;
 if not found then raise exception 'Booking link unavailable'; end if;
 if a.cancellation_state='approved' then return jsonb_build_object('state','cancelled','can_arrive',false); end if;
 select * into b from public.reservations where id=a.reservation_id for update;
 if not found or b.status is distinct from 'confirmed' then raise exception 'Booking link unavailable'; end if;
 begins:=(b.work_date+coalesce(b.start_day_offset,0)+b.start_time::time) at time zone 'Asia/Tokyo';
 ends:=(b.work_date+coalesce(b.end_day_offset,0)+b.end_time::time) at time zone 'Asia/Tokyo';
 at_time:=clock_timestamp();
 eligible:=coalesce(begins<=at_time+interval '30 minutes' and ends>=at_time and b.price_finalized_at is null
 and exists(select 1 from public.therapists t where t.id=b.therapist_id and t.active),false);
 select * into e from moonone_arrival_private.events where reservation_id=b.id;
 if e.arrival_id is null and p_submit then
   if not eligible then raise exception 'Arrival unavailable'; end if;
   insert into moonone_arrival_private.events(reservation_id) values(b.id)
    on conflict(reservation_id) do nothing;
   select * into e from moonone_arrival_private.events where reservation_id=b.id;
 end if;
 return jsonb_build_object('state',case when e.acknowledged_at is not null and e.acknowledged_by=b.therapist_id then 'acknowledged'
    when e.arrival_id is not null then 'arrived' when eligible then 'available' else 'unavailable' end,
    'can_arrive',eligible and e.arrival_id is null,
    'opens_at',begins-interval '30 minutes','arrived_at',e.arrived_at,
    'acknowledged_at',case when e.acknowledged_by=b.therapist_id then e.acknowledged_at else null end);
end $$;
revoke all on function moonone_arrival_private.customer_state(text,boolean) from public,anon,authenticated;
grant execute on function moonone_arrival_private.customer_state(text,boolean) to anon,authenticated;

-- Resolve only the cast represented by the existing unexpired cast token.
create function moonone_arrival_private.cast_identity(p_token text)
returns text language plpgsql security definer set search_path='' as $$
declare cast_id text;
begin
 if p_token is null or p_token !~ '^[0-9a-f]{64}$' then raise exception 'Cast link unavailable'; end if;
 select a.therapist_id into cast_id from public.cast_shift_access a
 join public.therapists t on t.id=a.therapist_id
 where a.token_hash=sha256(convert_to(p_token,'UTF8')) and a.expires_at>clock_timestamp() and t.active
 for share of a;
 if cast_id is null then raise exception 'Cast link unavailable'; end if;
 return cast_id;
end $$;
revoke all on function moonone_arrival_private.cast_identity(text) from public,anon,authenticated;

create function moonone_arrival_private.cast_list(p_token text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare cast_id text; today date;
begin
 cast_id:=moonone_arrival_private.cast_identity(p_token);
 today:=(clock_timestamp() at time zone 'Asia/Tokyo')::date;
 return coalesce((select jsonb_agg(to_jsonb(x) order by x.work_date,x.start_day_offset,x.start_time,x.reservation_id)
 from (select r.id as reservation_id,r.work_date,r.start_time,r.end_time,
 coalesce(r.start_day_offset,0) as start_day_offset,coalesce(r.end_day_offset,0) as end_day_offset,
 r.course_minutes,r.customer_name,coalesce(a.cancellation_state,'none') as cancellation_state,
 e.arrival_id,e.arrived_at,case when e.acknowledged_by=cast_id then e.acknowledged_at end as acknowledged_at
 from public.reservations r left join public.customer_booking_access a on a.reservation_id=r.id
 left join moonone_arrival_private.events e on e.reservation_id=r.id
 where r.therapist_id=cast_id and r.status='confirmed' and coalesce(a.cancellation_state,'none')<>'approved'
 and r.work_date between today-1 and today+30
 order by r.work_date,r.start_day_offset,r.start_time,r.id) x),'[]'::jsonb);
end $$;
revoke all on function moonone_arrival_private.cast_list(text) from public,anon,authenticated;
grant execute on function moonone_arrival_private.cast_list(text) to anon,authenticated;

create function moonone_arrival_private.cast_ack(p_token text,p_arrival_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare cast_id text; reservation_key text; b public.reservations%rowtype; e moonone_arrival_private.events%rowtype;
begin
 cast_id:=moonone_arrival_private.cast_identity(p_token);
 select reservation_id into reservation_key from moonone_arrival_private.events where arrival_id=p_arrival_id;
 select * into b from public.reservations where id=reservation_key and therapist_id=cast_id and status='confirmed' for update;
 if not found or exists(select 1 from public.customer_booking_access where reservation_id=b.id and cancellation_state='approved') then raise exception 'Arrival unavailable'; end if;
 update moonone_arrival_private.events set acknowledged_at=case when acknowledged_by=cast_id then acknowledged_at else clock_timestamp() end,acknowledged_by=cast_id
 where reservation_id=b.id and arrival_id=p_arrival_id returning * into e;
 if not found then raise exception 'Arrival unavailable'; end if;
 return jsonb_build_object('state','acknowledged','arrival_id',e.arrival_id,'acknowledged_at',e.acknowledged_at);
end $$;
revoke all on function moonone_arrival_private.cast_ack(text,uuid) from public,anon,authenticated;
grant execute on function moonone_arrival_private.cast_ack(text,uuid) to anon,authenticated;

create function moonone_arrival_private.admin_list()
returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if auth.uid() is null or not public.is_admin() then raise exception 'Admin only'; end if;
 return coalesce((select jsonb_agg(to_jsonb(x) order by x.arrived_at desc,x.reservation_id)
 from (select r.id as reservation_id,r.work_date,r.start_time,coalesce(r.start_day_offset,0) as start_day_offset,
 r.customer_name,t.name as therapist_name,e.arrival_id,e.arrived_at,
 case when e.acknowledged_by=r.therapist_id then e.acknowledged_at end as acknowledged_at
 from moonone_arrival_private.events e join public.reservations r on r.id=e.reservation_id
 left join public.therapists t on t.id=r.therapist_id
 left join public.customer_booking_access a on a.reservation_id=r.id
 where r.status='confirmed' and coalesce(a.cancellation_state,'none')<>'approved'
 and r.work_date >= (clock_timestamp() at time zone 'Asia/Tokyo')::date-1) x),'[]'::jsonb);
end $$;
revoke all on function moonone_arrival_private.admin_list() from public,anon,authenticated;
grant execute on function moonone_arrival_private.admin_list() to authenticated;

-- Reschedule = new visit; reassignment = keep arrival, notify new cast and invalidate old acknowledgment.
create function moonone_arrival_private.reset_for_booking_change()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.status is distinct from 'confirmed' or (new.work_date,new.start_time,new.start_day_offset)
 is distinct from (old.work_date,old.start_time,old.start_day_offset) then
  delete from moonone_arrival_private.events where reservation_id=new.id;
 elsif new.therapist_id is distinct from old.therapist_id then
  update moonone_arrival_private.events set acknowledged_at=null,acknowledged_by=null,arrival_id=gen_random_uuid() where reservation_id=new.id;
 end if;
 return new;
end $$;
revoke all on function moonone_arrival_private.reset_for_booking_change() from public,anon,authenticated;
create trigger moonone_arrival_visit_reset after update of therapist_id,work_date,start_time,start_day_offset,status
on public.reservations for each row execute function moonone_arrival_private.reset_for_booking_change();

-- Exposed RPC wrappers are invoker functions; sensitive implementation stays in the private schema.
create function public.customer_arrival_status(p_token text) returns jsonb language sql security invoker set search_path='' as
$$ select moonone_arrival_private.customer_state(p_token,false) $$;
create function public.customer_report_arrival(p_token text) returns jsonb language sql security invoker set search_path='' as
$$ select moonone_arrival_private.customer_state(p_token,true) $$;
create function public.cast_arrival_bookings(p_token text) returns jsonb language sql security invoker set search_path='' as
$$ select moonone_arrival_private.cast_list(p_token) $$;
create function public.cast_acknowledge_arrival(p_token text,p_arrival_id uuid) returns jsonb language sql security invoker set search_path='' as
$$ select moonone_arrival_private.cast_ack(p_token,p_arrival_id) $$;
create function public.admin_arrival_list() returns jsonb language sql security invoker set search_path='' as
$$ select moonone_arrival_private.admin_list() $$;
revoke all on function public.customer_arrival_status(text),public.customer_report_arrival(text),public.cast_arrival_bookings(text),public.cast_acknowledge_arrival(text,uuid),public.admin_arrival_list() from public,anon,authenticated;
grant execute on function public.customer_arrival_status(text),public.customer_report_arrival(text),public.cast_arrival_bookings(text),public.cast_acknowledge_arrival(text,uuid) to anon,authenticated;
grant execute on function public.admin_arrival_list() to authenticated;
