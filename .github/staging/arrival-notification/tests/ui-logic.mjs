import assert from 'node:assert/strict';
import {mountCustomerArrival} from '../../../../customer-arrival.mjs';
import {mountCastArrivals} from '../../../../cast-arrival.mjs';
import {mountAdminArrivals} from '../../../../admin-arrival.mjs';
class El {
 constructor(tag='div',doc=null){this.tagName=tag;this.ownerDocument=doc;this.hidden=false;this.disabled=false;this.children=[];this._text='';this.events={};this.isConnected=true;this.classList={add:()=>{}};}
 set textContent(v){this._text=String(v);this.children=[];} get textContent(){return this._text+this.children.map(n=>n.textContent).join('');}
 append(...nodes){this.children.push(...nodes);}
 replaceChildren(...nodes){this._text='';this.children=nodes;}
 setAttribute(k,v){this[k]=v;}
 addEventListener(k,fn){this.events[k]=fn;}
 querySelectorAll(tag){return this.children.flatMap(x=>[...(x.tagName===tag?[x]:[]),...x.querySelectorAll(tag)]);}
 click(){if(!this.disabled)this.onclick?.();this.events.click?.();}
}
class Doc{
 constructor(ids){this.hidden=false;this.events={};this.nodes=Object.fromEntries(ids.map(i=>[i,new El(i.includes('refresh')||i.includes('send')||i==='arrival-tab'?'button':'div',this)]));}
 getElementById(id){return this.nodes[id];}
 createElement(tag){return new El(tag,this);}
 addEventListener(k,fn){this.events[k]=fn;}
}
globalThis.window={confirm:()=>true};
const wait=()=>new Promise(r=>setTimeout(r,5));
const c=new Doc(['arrival-panel','arrival-status','arrival-send','arrival-refresh']);
let state='available',sent=0,acknowledged=false,fail=false;
const customerRpc=async name=>{
 if(fail)throw Error('Network');
 if(name==='customer_report_arrival'){sent++;state='arrived';}
 return {state,can_arrive:state==='available'};
};
const customer=mountCustomerArrival(c,customerRpc);customer.start();await wait();
assert.equal(c.nodes['arrival-send'].hidden,false);
c.nodes['arrival-send'].click();c.nodes['arrival-send'].click();await wait();
assert.equal(sent,1);assert.match(c.nodes['arrival-status'].textContent,/送りました/);
const ids=['arrival-page','arrival-list','arrival-list-status','arrival-banner','arrival-tab','arrival-list-refresh'];
const a=new Doc(ids),b=new Doc(ids);
const ownRow={reservation_id:'fake',customer_name:'架空客A',work_date:'2026-12-28',start_time:'14:00',end_time:'15:00',start_day_offset:0,end_day_offset:0,course_minutes:60,arrival_id:'fake-event'};
const ca=mountCastArrivals(a,async(name,args)=>{
 if(name==='cast_acknowledge_arrival'){assert.equal(args.p_arrival_id,'fake-event');acknowledged=true;state='acknowledged';return {state:'acknowledged'};}
 return [{...ownRow,acknowledged_at:acknowledged?'now':null}];
},{intervalMs:100000});
const cb=mountCastArrivals(b,async()=>[{...ownRow,customer_name:'架空客B',arrival_id:null}],{intervalMs:100000});
await wait();assert.match(a.nodes['arrival-list'].textContent,/架空客A/);assert.equal(a.nodes['arrival-banner'].hidden,false);
assert.doesNotMatch(b.nodes['arrival-list'].textContent,/架空客A/);assert.equal(b.nodes['arrival-banner'].hidden,true);
a.nodes['arrival-list'].querySelectorAll('button')[0].click();await wait();
assert.match(a.nodes['arrival-list'].textContent,/到着確認済み/);assert.equal(a.nodes['arrival-banner'].hidden,true);
c.nodes['arrival-refresh'].click();await wait();assert.match(c.nodes['arrival-status'].textContent,/確認しました/);
fail=true;c.nodes['arrival-refresh'].click();await wait();assert.match(c.nodes['arrival-status'].textContent,/確認できません/);assert.equal(c.nodes['arrival-send'].hidden,true);
customer.pause();assert.equal(c.nodes['arrival-panel'].hidden,true);
ca.stop();cb.stop();assert.equal(a.nodes['arrival-list'].children.length,0);
const d=new Doc(['admin']);mountAdminArrivals(d.nodes.admin,async()=>({data:[{therapist_name:'テストA',customer_name:'架空客A',work_date:'2026-12-28',start_time:'14:00',acknowledged_at:'now'}]}));await wait();
assert.match(d.nodes.admin.textContent,/テストA.*架空客A.*確認済み/);
d.nodes.admin.isConnected=false;
console.log('PASS: customer click, duplicate click, cast display/ack, customer acknowledgment, network error, invalidation, manager adapter (DOM test double; not real browser)');
process.exit(0);
