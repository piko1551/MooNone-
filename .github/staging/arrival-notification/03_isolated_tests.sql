-- ISOLATED ONLY. Synthetic rows are rolled back, even on success.
begin;
insert into public.therapists(id,name,active) values ('arrival-test-a','テストA',true),('arrival-test-b','テストB',true),('arrival-test-inactive','テスト休止',false);
insert into public.cast_shift_access(therapist_id,token_hash,expires_at)
 values ('arrival-test-a',sha256(convert_to(repeat('a',64),'UTF8')),clock_timestamp()+interval '1 day'),
 ('arrival-test-b',sha256(convert_to(repeat('b',64),'UTF8')),clock_timestamp()+interval '1 day'),
 ('arrival-test-inactive',sha256(convert_to(repeat('d',64),'UTF8')),clock_timestamp()+interval '1 day');
with fixtures(id,cast_id,nickname,mins,status) as (
 values ('arrival-test-r1','arrival-test-a','架空客A',5,'confirmed'),
 ('arrival-test-r2','arrival-test-b','架空客B',5,'confirmed'),
 ('arrival-test-future','arrival-test-a','架空未来客',180,'confirmed'),
 ('arrival-test-cancel','arrival-test-a','架空取消客',5,'confirmed'),
 ('arrival-test-expired','arrival-test-a','架空期限切れ客',5,'confirmed'),
 ('arrival-test-hold','arrival-test-a','架空仮予約客',5,'hold')
), slots as (select *, date_trunc('minute',clock_timestamp() at time zone 'Asia/Tokyo')+make_interval(mins=>mins) as starts from fixtures)
insert into public.reservations(id,therapist_id,customer_name,work_date,start_time,end_time,start_day_offset,end_day_offset,course_minutes,status)
select id,cast_id,nickname,starts::date,to_char(starts,'HH24:MI'),to_char(starts+interval '1 hour','HH24:MI'),0,(starts+interval '1 hour')::date-starts::date,60,status from slots;
insert into public.customer_booking_access(reservation_id,token_hash,expires_at,cancellation_state)
 select id,sha256(convert_to(repeat(c,64),'UTF8')),clock_timestamp()+ttl,state from (values
 ('arrival-test-r1','1',interval '1 day','none'),('arrival-test-r2','2',interval '1 day','none'),
 ('arrival-test-future','3',interval '1 day','none'),('arrival-test-cancel','4',interval '1 day','approved'),
 ('arrival-test-expired','5',interval '-1 minute','none'),('arrival-test-hold','6',interval '1 day','none')) v(id,c,ttl,state);
insert into public.admins(user_id) values ('feac0000-0000-4000-8000-000000000001');
set local role anon;
do $$
declare x jsonb;y jsonb; a jsonb; b jsonb; event uuid; ack jsonb;
begin
 if public.customer_arrival_status(repeat('1',64))->>'state'<>'available' then raise exception 'test available failed'; end if;
 x:=public.customer_report_arrival(repeat('1',64)); y:=public.customer_report_arrival(repeat('1',64));
 if x->>'state'<>'arrived' or x->>'arrived_at' is distinct from y->>'arrived_at' then raise exception 'duplicate failed'; end if;
 a:=public.cast_arrival_bookings(repeat('a',64)); b:=public.cast_arrival_bookings(repeat('b',64));
 if jsonb_array_length(a)<>3 or jsonb_array_length(b)<>1 then raise exception 'cast list failed % %',a,b; end if;
 if a::text like '%架空客B%' or b::text like '%架空客A%' or a::text like '%customer_phone%' then raise exception 'cross cast/private data leaked'; end if;
 select (r->>'arrival_id')::uuid into event from jsonb_array_elements(a) r where r->>'reservation_id'='arrival-test-r1';
 if event is null then raise exception 'notification missing'; end if;
 begin perform public.cast_acknowledge_arrival(repeat('b',64),event); raise exception 'SHOULD DENY'; exception when raise_exception then if sqlerrm<>'Arrival unavailable' then raise; end if; end;
 ack:=public.cast_acknowledge_arrival(repeat('a',64),event);
 if ack->>'state'<>'acknowledged' or public.customer_arrival_status(repeat('1',64))->>'state'<>'acknowledged' then raise exception 'ack failed'; end if;
 if public.cast_acknowledge_arrival(repeat('a',64),event)->>'acknowledged_at' is distinct from ack->>'acknowledged_at' then raise exception 'ack duplicate'; end if;
 if public.customer_arrival_status(repeat('2',64))->>'state'<>'available' then raise exception 'customer isolation failed'; end if;
 if public.customer_arrival_status(repeat('4',64))->>'state'<>'cancelled' then raise exception 'cancelled failed'; end if;
 begin perform public.customer_report_arrival(repeat('3',64)); raise exception 'SHOULD DENY'; exception when raise_exception then if sqlerrm<>'Arrival unavailable' then raise; end if; end;
 begin perform public.customer_report_arrival(repeat('5',64)); raise exception 'SHOULD DENY'; exception when raise_exception then if sqlerrm<>'Booking link unavailable' then raise; end if; end;
 begin perform public.customer_report_arrival(repeat('6',64)); raise exception 'SHOULD DENY'; exception when raise_exception then if sqlerrm<>'Booking link unavailable' then raise; end if; end;
 begin perform public.customer_report_arrival('invalid'); raise exception 'SHOULD DENY'; exception when raise_exception then if sqlerrm<>'Booking link unavailable' then raise; end if; end;
 begin perform public.cast_arrival_bookings(repeat('d',64)); raise exception 'SHOULD DENY'; exception when raise_exception then if sqlerrm<>'Cast link unavailable' then raise; end if; end;
 begin perform public.admin_arrival_list(); raise exception 'SHOULD DENY'; exception when insufficient_privilege then null; end;
 begin perform count(*) from moonone_arrival_private.events; raise exception 'SHOULD DENY'; exception when insufficient_privilege then null; end;
end $$;
reset role;
update public.reservations set therapist_id='arrival-test-b' where id='arrival-test-r1';
set local role anon;
do $$
declare a jsonb;b jsonb; e jsonb;
begin
 a:=public.cast_arrival_bookings(repeat('a',64)); b:=public.cast_arrival_bookings(repeat('b',64));
 if a::text like '%架空客A%' or b::text not like '%架空客A%' then raise exception 'reassignment leakage'; end if;
 select r into e from jsonb_array_elements(b) r where r->>'reservation_id'='arrival-test-r1';
 if e->>'arrival_id' is null or e->>'acknowledged_at' is not null then raise exception 'reassign ack reset'; end if;
 if public.customer_arrival_status(repeat('1',64))->>'state'<>'arrived' then raise exception 'reassign status'; end if;
 perform public.cast_acknowledge_arrival(repeat('b',64),(e->>'arrival_id')::uuid);
end $$;
reset role;
set local role authenticated;
select set_config('request.jwt.claim.sub','feac0000-0000-4000-8000-000000000002',true);
do $$ begin
 begin perform public.admin_arrival_list(); raise exception 'SHOULD DENY'; exception when raise_exception then if sqlerrm<>'Admin only' then raise; end if; end;
end $$;
select set_config('request.jwt.claim.sub','feac0000-0000-4000-8000-000000000001',true);
do $$ begin
 if not exists(select 1 from jsonb_array_elements(public.admin_arrival_list()) r where r->>'reservation_id'='arrival-test-r1' and r->>'therapist_name'='テストB' and r->>'acknowledged_at' is not null) then raise exception 'manager list failed'; end if;
end $$;
reset role;
update public.reservations set work_date=work_date+1 where id='arrival-test-r1';
set local role anon;
do $$ begin
 if public.customer_arrival_status(repeat('1',64))->>'state'<>'unavailable' then raise exception 'reschedule reset failed'; end if;
end $$;
reset role;
select 'PASS: customer token, duplicates, cast separation, cross-cast denial, acknowledgement, reassignment, reschedule, expired/invalid, hold/cancelled, inactive cast, manager authorization, direct table denial' as result;
rollback;
