import {parseToken,makeShiftRpc} from './cast-shift.mjs';
export function mountCastArrivals(doc,rpc,{intervalMs=10000}={}){
 const root=doc.getElementById('arrival-page'),list=doc.getElementById('arrival-list'),status=doc.getElementById('arrival-list-status'),banner=doc.getElementById('arrival-banner'),tab=doc.getElementById('arrival-tab'),refresh=doc.getElementById('arrival-list-refresh');
 let stopped=false,busy=false,timer=null,rev=0,signature='';
 const time=(s,o)=> (Number(o)?'翌日 ':'')+String(s||'').slice(0,5);
 const create=(tag,text)=>{const n=doc.createElement(tag);n.textContent=text;return n;};
 function clear(){signature='';list.replaceChildren();banner.hidden=true;tab.textContent='予約・到着';}
 function render(rows){
  if(!Array.isArray(rows))throw Error('Invalid list');
  const count=rows.filter(r=>r.arrival_id&&!r.acknowledged_at).length;
  tab.textContent=count?'予約・到着（'+count+'）':'予約・到着';
  banner.hidden=!count;banner.textContent=count?'🔔 到着連絡 '+count+'件　確認してください':'';
  const next=JSON.stringify(rows);if(next===signature)return;signature=next;
  const cards=[];
  for(const r of rows){
   const item=doc.createElement('div');item.className='portal-record';
   const state=r.acknowledged_at?'到着確認済み':r.arrival_id?'お客様が到着しました':r.cancellation_state==='pending'?'キャンセル申請中':'予約確定';
   item.append(create('strong',r.work_date+'　'+time(r.start_time,r.start_day_offset)+'〜'+time(r.end_time,r.end_day_offset)),create('p',(r.customer_name||'お名前未登録')+' ／ '+(r.course_minutes||'－')+'分'),create('p',state));
   if(r.arrival_id&&!r.acknowledged_at){item.classList.add('arrival-new');const b=create('button','到着を確認する');b.type='button';b.onclick=()=>ack(r.arrival_id);item.append(b);}
   cards.push(item);
  }
  list.replaceChildren(...cards);if(!rows.length)list.textContent='該当する予約はありません。';
 }
 async function run(action=null){
  if(stopped||busy)return;
  const n=++rev;busy=true;clearTimeout(timer);refresh.disabled=true;
  for(const b of list.querySelectorAll('button'))b.disabled=true;
  try{
   if(action){const result=await rpc('cast_acknowledge_arrival',{p_arrival_id:action});if(result?.state!=='acknowledged')throw Error('Uncertain');}
   const rows=await rpc('cast_arrival_bookings');if(stopped||n!==rev)return;
   render(rows);status.textContent='最新の予約状況を表示しています。';
  }catch{if(!stopped&&n===rev){clear();status.textContent='予約状況を取得できません。専用URLを確認するか、再読込してください。';}}
  finally{busy=false;if(!stopped){refresh.disabled=false;for(const b of list.querySelectorAll('button'))b.disabled=false;timer=setTimeout(()=>{if(!doc.hidden)run();else schedule();},intervalMs);}}
 }
 function schedule(){clearTimeout(timer);if(!stopped)timer=setTimeout(()=>{if(!doc.hidden)run();else schedule();},intervalMs);}
 function ack(id){if(!busy&&!stopped)run(id);}
 refresh.onclick=()=>run();tab.addEventListener('click',()=>run());
 doc.addEventListener('visibilitychange',()=>{if(!doc.hidden&&!stopped)run();});
 function stop(){stopped=true;rev++;clearTimeout(timer);clear();root.hidden=true;}
 run();return {stop,refresh:()=>run()};
}
if(typeof document!=='undefined'){
 const token=parseToken(location.hash);
 if(token){
  const controller=mountCastArrivals(document,makeShiftRpc(token));
  const invalidate=()=>{controller.stop();document.getElementById('panel').hidden=true;location.reload();};
  window.addEventListener('hashchange',invalidate);
  window.addEventListener('pageshow',e=>{if(e.persisted)invalidate();});
 }
}
