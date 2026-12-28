import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {execFile} from 'node:child_process';
import {promisify} from 'node:util';
import {makeShiftRpc} from './cast-shift.mjs';
const f=JSON.parse(readFileSync(new URL('./runtime.json',import.meta.url),'utf8')),run=promisify(execFile);
assert.equal(f.origin,'https://lypwrpfzlmxpsfhryrvh.supabase.co','isolated project required');
const url='https://piko1551.github.io/MooNone-/customer-booking.html';
const requests=[];
async function liveFetch(uri,opts){
 assert.ok(uri.startsWith(f.origin+'/rest/v1/rpc/'));
 const n=uri.split('/').pop();
 assert.ok(['customer_booking_summary','customer_arrival_status','customer_report_arrival','cast_arrival_bookings','cast_acknowledge_arrival'].includes(n));
 requests.push(n);
 const params=['--silent','--show-error','--max-time','15','-w','\n%{http_code}','-X','POST',uri];
 for(const [k,v] of Object.entries(opts.headers??{}))params.push('-H',k+': '+v);
 params.push('--data-binary',opts.body);
 const {stdout}=await run('curl',params);
 const i=stdout.lastIndexOf('\n'),code=Number(stdout.slice(i+1)),data=JSON.parse(stdout.slice(0,i));
 if(code>=400)console.log('HTTP',n,code);
 return {ok:code>=200&&code<300,json:async()=>data};
}
const castA=makeShiftRpc(f.a,liveFetch),castB=makeShiftRpc(f.b,liveFetch);
class El{constructor(){this.hidden=false;this.disabled=false;this.children=[];this._text='';this.events={};this.value='';}set textContent(v){this._text=String(v);this.children=[]}get textContent(){return this._text+this.children.map(x=>x.textContent).join('')}append(...n){this.children.push(...n)}replaceChildren(...n){this._text='';this.children=n}addEventListener(k,fn){this.events[k]=fn}removeAttribute(k){delete this[k]}click(){if(!this.disabled){this.onclick?.();this.events.click?.()}}}
const html=readFileSync(new URL('./customer-booking.html',import.meta.url),'utf8'),nodes=new Map([...html.matchAll(/\bid="([^"]+)"/g)].map(m=>[m[1],new El()]));
globalThis.document={getElementById:id=>nodes.get(id),createElement:()=>new El(),addEventListener:()=>{},hidden:false};
globalThis.location={hash:'#token='+f.c,get href(){return url+'#token='+f.c},set href(v){throw Error('unexpected navigation')},reload(){throw Error('unexpected reload')}};
globalThis.window={addEventListener:()=>{},confirm:()=>true};
globalThis.fetch=liveFetch;
const el=id=>nodes.get(id);
async function wait(pred,label){for(let i=0;i<160;i++){if(pred())return;await new Promise(r=>setTimeout(r,150));}throw Error('Timeout '+label+': '+el('notice').textContent+' / '+el('arrival-status').textContent);}
await import('./customer-booking.mjs');
await wait(()=>el('booking').textContent.includes('架空実接続テストA') && !el('arrival-send').hidden && !el('arrival-send').disabled,'summary/status');
console.log('PASS real customer summary and available arrival button');
const [a0,b0]=await Promise.all([castA('cast_arrival_bookings'),castB('cast_arrival_bookings')]);
assert.equal(a0.length,1);assert.equal(b0.length,1);assert.equal(a0[0].reservation_id,f.id+'-r1');assert.equal(b0[0].reservation_id,f.id+'-r2');
el('arrival-send').click();el('arrival-send').click();
await wait(()=>el('arrival-status').textContent.includes('送りました'),'arrival');
const a1=await castA('cast_arrival_bookings'),b1=await castB('cast_arrival_bookings');
assert.ok(a1[0].arrival_id);assert.equal(b1[0].arrival_id,null);
await assert.rejects(()=>castB('cast_acknowledge_arrival',{p_arrival_id:a1[0].arrival_id}));
assert.equal((await castA('cast_acknowledge_arrival',{p_arrival_id:a1[0].arrival_id})).state,'acknowledged');
el('arrival-refresh').click();
await wait(()=>el('arrival-status').textContent.includes('確認しました'),'ack');
assert.equal(requests.filter(x=>x==='customer_report_arrival').length,1);
console.log('PASS real isolated API: actual customer page module, cast RPC isolation, forbidden cross-cast acknowledgement, assigned acknowledgement, customer update, duplicate click; no SMS');
process.exit(0);
