import {API_ORIGIN,PUBLIC_KEY} from './release-config.mjs';
export function parseToken(fragment){
 const t=new URLSearchParams(fragment.replace(/^#/,'')).get('token');
 return /^[0-9a-f]{64}$/.test(t||'')?t:null;
}
export function makeShiftRpc(token,fetcher=fetch){
 return async (name,args={})=>{
  if(!['cast_shift_summary','cast_shift_save','cast_shift_delete','cast_portal_rewards','cast_portal_diary_list','cast_portal_diary_save','cast_portal_diary_hide','cast_arrival_bookings','cast_acknowledge_arrival'].includes(name)||!token)throw Error('専用URLが無効です');
  const response=await fetcher(API_ORIGIN+'/rest/v1/rpc/'+name,{method:'POST',headers:{apikey:PUBLIC_KEY,'Content-Type':'application/json'},body:JSON.stringify({...args,p_token:token}),cache:'no-store',referrerPolicy:'no-referrer'});
  const data=await response.json();
  if(!response.ok){
   const known=['シフト提出URLが無効です','出勤情報が見つかりません','予約があるか開始済みのシフトです。店長へLINEで連絡してください','未来の出勤日と15分単位の開始・終了時刻を指定してください','出勤時間が重複しています','タイトル100文字・本文2000文字以内で入力してください','写真は圧縮JPEG形式で150KB以内にしてください','写真を読み込めません','写真を選択してください','日記が見つかりません'];
   throw Error(known.includes(data?.message)?data.message:'処理を確認できません。再試行してください。');
  }
  return data;
 };
}
export function mountShiftPage(doc,rpc,confirmAction=window.confirm.bind(window)){
 const $=id=>doc.getElementById(id),notice=$('notice'),panel=$('panel'),form=$('shift-form'),date=$('date'),start=$('start'),end=$('end'),save=$('save'),cancel=$('cancel-edit'),list=$('shifts'),batch=$('batch-form'),calendar=$('calendar'),rows=$('selected-days'),batchSave=$('batch-save'),allStart=$('all-start'),allEnd=$('all-end');
 let edit=null,busy=false,today=null,lastDate=null,month=null,shifts=[],revision=0;
 const picked=new Map(),week=['日','月','火','水','木','金','土'];
 const dateKey=d=>d.toISOString().slice(0,10);
 const monthKey=d=>d.slice(0,7);
 const asDate=d=>new Date(d+'T00:00:00Z');
 const label=d=>d.slice(5).replace('-','/')+'（'+week[asDate(d).getUTCDay()]+'）';
 const nextMonth=(m,delta)=>{const d=asDate(m+'-01');d.setUTCMonth(d.getUTCMonth()+delta);return monthKey(dateKey(d));};
 function fillTimes(select,value){
  for(let m=0;m<1440;m+=15){const v=String(Math.floor(m/60)).padStart(2,'0')+':'+String(m%60).padStart(2,'0');const o=doc.createElement('option');o.value=v;o.textContent=v;select.append(o);}
  select.value=value;
 }
 for(const [s,v] of [[start,'12:00'],[end,'20:00'],[allStart,'12:00'],[allEnd,'20:00']])fillTimes(s,v);
 function state(v){
  busy=v;
  for(const b of [...batch.querySelectorAll('button,select'),...form.querySelectorAll('button,select,input'),...list.querySelectorAll('button'),$('reload')])b.disabled=v;
  if(!v){for(const b of calendar.querySelectorAll('button'))b.disabled=b.dataset.unavailable==='true';$('prev-month').disabled=month<=monthKey(today||'');$('next-month').disabled=month>=monthKey(lastDate||'');batchSave.disabled=!picked.size;$('clear-days').disabled=!picked.size;}
 }
 function resetEdit(){edit=null;form.hidden=true;batch.hidden=false;cancel.hidden=true;}
 function beginEdit(s){edit=s.id;batch.hidden=true;form.hidden=false;save.textContent='変更を保存する';cancel.hidden=false;date.value=s.work_date;start.value=s.start_time;end.value=s.end_time;form.scrollIntoView({block:'start'});}
 const say=m=>{notice.textContent=m;notice.scrollIntoView({block:'nearest'});};
 function renderCalendar(){
  calendar.replaceChildren();$('month-label').textContent=month.slice(0,4)+'年'+Number(month.slice(5))+'月';
  const d=asDate(month+'-01');
  for(let i=0;i<d.getUTCDay();i++)calendar.append(doc.createElement('span'));
  const registered=new Set(shifts.map(s=>s.work_date));
  while(monthKey(dateKey(d))===month){
   const key=dateKey(d),b=doc.createElement('button');b.type='button';b.className='day';b.textContent=String(d.getUTCDate());b.dataset.date=key;b.dataset.unavailable=String(key<today||key>lastDate);b.setAttribute('aria-pressed',String(picked.has(key)));b.setAttribute('aria-label',key+(registered.has(key)?' 登録済み':''));
   if(registered.has(key)){const tag=doc.createElement('small');tag.textContent='登録済';b.append(tag);}
   b.disabled=busy||b.dataset.unavailable==='true';
   b.onclick=()=>{if(busy)return;if(picked.has(key))picked.delete(key);else picked.set(key,{start:allStart.value,end:allEnd.value});renderSelection();renderCalendar();state(false);};
   calendar.append(b);d.setUTCDate(d.getUTCDate()+1);
  }
 }
 function renderSelection(){
  $('selection-count').textContent=picked.size+'日選択中';$('batch-times').hidden=!picked.size;rows.replaceChildren();
  for(const [key,slot] of [...picked].sort(([a],[b])=>a.localeCompare(b))){
   const row=doc.createElement('div');row.className='batch-day';const title=doc.createElement('strong');title.textContent=label(key);row.append(title);
   const pair=doc.createElement('div');pair.className='time-pair';
   for(const [field,name] of [['start','開始'],['end','終了']]){
    const l=doc.createElement('label');l.textContent=name;const sel=doc.createElement('select');sel.dataset.date=key;sel.dataset.field=field;sel.setAttribute('aria-label',key+' '+name);fillTimes(sel,slot[field]);sel.onchange=()=>{slot[field]=sel.value;};l.append(sel);pair.append(l);
   }
   row.append(pair);rows.append(row);
  }
  batchSave.textContent=picked.size?picked.size+'日分のシフトをまとめて提出':'選択したシフトをまとめて提出';
 }
 function render(data,preserve=false){
  if(!data||typeof data.name!=='string'||!Array.isArray(data.shifts)||!/^\d{4}-\d{2}-\d{2}$/.test(data.today)||!/^\d{4}-\d{2}-\d{2}$/.test(data.last_date))throw Error('出勤情報を確認できません');
  $('cast-name').textContent=data.name+' さん';today=data.today;lastDate=data.last_date;shifts=data.shifts;date.min=today;date.max=lastDate;
  if(!preserve){picked.clear();month=monthKey(today);}else{for(const [key,slot] of picked){if(key<today||key>lastDate||shifts.some(s=>s.work_date===key&&s.start_time===slot.start&&s.end_time===slot.end))picked.delete(key);}if(month<monthKey(today)||month>monthKey(lastDate))month=monthKey(today);}
  resetEdit();renderCalendar();renderSelection();list.replaceChildren();
  for(const s of shifts){
   const item=doc.createElement('section'),label=doc.createElement('p');
   label.textContent=s.work_date+' '+s.start_time+'〜'+(s.end_time<s.start_time?'翌':'')+s.end_time;item.append(label);
   if(s.can_edit){const b=doc.createElement('button'),d=doc.createElement('button');b.type=d.type='button';b.textContent='編集';d.textContent='削除';b.onclick=()=>{if(!busy)beginEdit(s)};d.onclick=async()=>{if(!busy&&confirmAction('このシフトを削除しますか？'))await mutate('cast_shift_delete',{p_shift_id:s.id},'削除しました。');};item.append(b,d);}
   else{const p=doc.createElement('p');p.textContent='変更・削除は店長へLINEで連絡';item.append(p);}
   list.append(item);
  }
  if(!shifts.length)list.textContent='登録済みシフトはありません。';
  panel.hidden=false;
 }
 async function load(message='',preserve=false){
  const n=++revision;state(true);
  try{const data=await rpc('cast_shift_summary');if(n!==revision)return;render(data,preserve);notice.textContent=message||'シフトを確認・提出できます。';}
  catch(e){if(n===revision){panel.hidden=true;notice.textContent=(message?message+'\n':'')+(e.message||'専用URLを確認できません。')+' ページを開き直して登録済み情報を確認してください。';}}
  finally{if(n===revision)state(false);}
 }
 async function mutate(name,args,message){
  state(true);notice.textContent='保存中…';
  try{const saved=await rpc(name,args);if(!saved)throw Error('保存を確認できません。');await load(message,true);say(notice.textContent);}
  catch(e){say(e.message||'保存できませんでした。');state(false);}
 }
 $('prev-month').onclick=()=>{if(!busy){month=nextMonth(month,-1);renderCalendar();state(false);}};
 $('next-month').onclick=()=>{if(!busy){month=nextMonth(month,1);renderCalendar();state(false);}};
 $('clear-days').onclick=()=>{if(!busy){picked.clear();renderCalendar();renderSelection();state(false);}};
 $('apply-times').onclick=()=>{if(busy)return;for(const slot of picked.values()){slot.start=allStart.value;slot.end=allEnd.value;}renderSelection();state(false);};
 batch.onsubmit=async e=>{
  e.preventDefault();if(busy||!picked.size)return;
  const plan=[...picked].sort(([a],[b])=>a.localeCompare(b));
  for(const [key,slot] of plan){
   if(slot.start===slot.end){say(label(key)+'：開始・終了時刻を変えてください。');return;}
   if(shifts.some(s=>s.work_date===key&&s.start_time===slot.start&&s.end_time===slot.end)){say(label(key)+'：同じ時間のシフトが登録済みです。選択を解除してください。');return;}
  }
  if(!confirmAction(plan.length+'日分のシフトを公開しますか？'))return;
  state(true);let completed=0,failed=null;
  for(const [key,slot] of plan){
   batchSave.textContent=(completed+1)+' / '+plan.length+'日 登録中…';
   try{const result=await rpc('cast_shift_save',{p_shift_id:null,p_work_date:key,p_start_time:slot.start,p_end_time:slot.end});if(!result?.id)throw Error('保存を確認できません。');picked.delete(key);completed++;}
   catch(e){failed=label(key)+'：'+(e.message||'登録を確認できません。');break;}
  }
  const message=failed?completed+' / '+plan.length+'日分の登録が完了しました。\n'+failed+'\n登録済みを確認し、残りの日程を必要に応じて修正して再提出してください。':completed+'日分のシフトを提出・公開しました。';
  await load(message,true);say(notice.textContent);
 };
 form.onsubmit=async e=>{e.preventDefault();if(busy||!edit||!form.reportValidity())return;if(start.value===end.value){say('開始・終了時刻を変えてください。');return;}if(!confirmAction('このシフトの変更を公開しますか？'))return;await mutate('cast_shift_save',{p_shift_id:edit,p_work_date:date.value,p_start_time:start.value,p_end_time:end.value},'変更しました。');};
 cancel.onclick=resetEdit;$('reload').onclick=()=>load('',true);return load();
}
if(typeof document!=='undefined'){
 const token=parseToken(location.hash);
 if(!token)document.getElementById('notice').textContent='専用URLが無効です。店長に再発行を依頼してください。';
 else mountShiftPage(document,makeShiftRpc(token));
}
