import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {prepareConfirmationSms,readBookingToken} from '../../../../booking-link.mjs';
import {makeShiftRpc} from '../../../../cast-shift.mjs';
const TOKEN='1'.repeat(64), CAST='a'.repeat(64), url='https://piko1551.github.io/MooNone-/customer-booking.html';
const sms='sms:00000000000&body='+encodeURIComponent('架空のお客様\n60分 14000円');
let issued=0;const composed=await prepareConfirmationSms({rpc:async(name,args)=>{assert.equal(name,'admin_issue_customer_booking_link');assert.deepEqual(args,{p_reservation_id:'fixture-A'});issued++;return {data:TOKEN,error:null}},reservationId:'fixture-A',existingSms:sms,page:url});
assert.equal(issued,1);assert.ok(composed.startsWith('sms:00000000000&body='));const body=decodeURIComponent(composed.split('&body=')[1]);assert.ok(body.startsWith('架空のお客様\n60分 14000円'));const embedded=body.match(/https:\/\/[^\s]+/)[0];assert.equal(readBookingToken(new URL(embedded).hash),TOKEN);assert.match(body,/共有しないでください/);assert.equal(readBookingToken('#token='+TOKEN+'&token='+CAST),null);
let cr=0;const castRpc=makeShiftRpc(CAST,async (uri,opts)=>{cr++;assert.deepEqual(JSON.parse(opts.body),cr===1?{p_token:CAST}:{p_arrival_id:'event-test',p_token:CAST});assert.match(uri,cr===1?/\/cast_arrival_bookings$/:/\/cast_acknowledge_arrival$/);return {ok:true,json:async()=>cr===1?[]:{state:'acknowledged'}}});
assert.deepEqual(await castRpc('cast_arrival_bookings'),[]);assert.equal((await castRpc('cast_acknowledge_arrival',{p_arrival_id:'event-test'})).state,'acknowledged');await assert.rejects(()=>castRpc('admin_arrival_list'));assert.equal(cr,2);
class El{constructor(){this.hidden=false;this.disabled=false;this.children=[];this._text='';this.events={};this.value='';}set textContent(v){this._text=String(v);this.children=[]}get textContent(){return this._text+this.children.map(x=>x.textContent).join('')}append(...n){this.children.push(...n)}replaceChildren(...n){this._text='';this.children=n}addEventListener(k,fn){this.events[k]=fn}removeAttribute(k){delete this[k]}click(){if(!this.disabled){this.onclick?.();this.events.click?.()}}}
const html=readFileSync(new URL('../../../../customer-booking.html',import.meta.url),'utf8'),nodes=new Map([...html.matchAll(/\bid="([^"]+)"/g)].map(m=>[m[1],new El()]));
globalThis.document={getElementById:id=>nodes.get(id),createElement:()=>new El(),addEventListener:()=>{},hidden:false};
const navs=[];globalThis.location={hash:'#token='+TOKEN,get href(){return url+'#token='+TOKEN},set href(v){navs.push(v)},reload(){throw Error('unexpected reload')}};globalThis.window={addEventListener:()=>{},confirm:()=>true};
const summary={status:'confirmed',cancellation_state:'none',therapist_name:'テストA',work_date:'2026-12-28',start_time:'14:00',end_time:'15:00',course_minutes:60,oil_type:'ノーマル',total_amount:14000,can_request_cancel:true,can_change:true};let state='available',calls=[];
globalThis.fetch=async (uri,opts)=>{const n=uri.split('/').pop(),args=JSON.parse(opts.body);assert.equal(args.p_token,TOKEN);calls.push(n);let data;
 if(n==='customer_booking_summary')data=summary;
 else if(n==='customer_arrival_status')data={state,can_arrive:state==='available'};
 else if(n==='customer_report_arrival'){state='arrived';data={state,can_arrive:false}}
 else if(n==='customer_request_booking_cancellation')data={cancellation_state:'pending'};
 else throw Error('Unexpected RPC '+n);
 return {ok:true,json:async()=>data};};
await import('../../../../customer-booking.mjs');const wait=()=>new Promise(r=>setTimeout(r,15));await wait();const el=id=>nodes.get(id);assert.match(el('booking').textContent,/テストA/);assert.equal(el('actions').hidden,false);assert.equal(el('change-panel').hidden,false);assert.equal(el('arrival-send').hidden,false);el('arrival-send').click();el('arrival-send').click();await wait();assert.equal(calls.filter(c=>c==='customer_report_arrival').length,1);assert.match(el('arrival-status').textContent,/送りました/);state='acknowledged';el('arrival-refresh').click();await wait();assert.match(el('arrival-status').textContent,/確認しました/);el('cancel').click();await wait();assert.equal(calls.filter(c=>c==='customer_request_booking_cancellation').length,1);assert.equal(navs.length,1);assert.match(navs[0],/^sms:/);assert.match(decodeURIComponent(navs[0]),/キャンセル申請/);assert.equal(el('store-notice').hidden,false);
console.log('PASS: existing confirmation SMS body/link, cast RPC allowlist/token, actual customer page module (mock DOM + mocked network), arrival, double click, acknowledgment, existing cancellation SMS draft. No SMS sent.');process.exit(0);
