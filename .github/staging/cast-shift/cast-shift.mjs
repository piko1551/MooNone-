import {API_ORIGIN,PUBLIC_KEY} from './release-config.mjs';
export function parseToken(fragment){
 const t=new URLSearchParams(fragment.replace(/^#/,'')).get('token');
 return /^[0-9a-f]{64}$/.test(t||'')?t:null;
}
export function makeShiftRpc(token,fetcher=fetch){
 return async (name,args={})=>{
  if(!['cast_shift_summary','cast_shift_save','cast_shift_delete'].includes(name)||!token)throw Error('専用URLが無効です');
  const response=await fetcher(API_ORIGIN+'/rest/v1/rpc/'+name,{method:'POST',headers:{apikey:PUBLIC_KEY,'Content-Type':'application/json'},body:JSON.stringify({...args,p_token:token}),cache:'no-store',referrerPolicy:'no-referrer'});
  const data=await response.json();
  if(!response.ok){
   const known=['シフト提出URLが無効です','出勤情報が見つかりません','予約があるか開始済みのシフトです。店長へLINEで連絡してください','未来の出勤日と15分単位の開始・終了時刻を指定してください','出勤時間が重複しています'];
   throw Error(known.includes(data?.message)?data.message:'処理を確認できません。再試行してください。');
  }
  return data;
 };
}
export function mountShiftPage(doc,rpc,confirmAction=window.confirm.bind(window)){
 const $=id=>doc.getElementById(id),notice=$('notice'),panel=$('panel'),form=$('shift-form'),date=$('date'),start=$('start'),end=$('end'),save=$('save'),cancel=$('cancel-edit'),list=$('shifts');
 let edit=null,busy=false,today=null,revision=0;
 for(let m=0;m<1440;m+=15){
  const value=String(Math.floor(m/60)).padStart(2,'0')+':'+String(m%60).padStart(2,'0');
  for(const select of [start,end]){const o=doc.createElement('option');o.value=value;o.textContent=value;select.append(o);}
 }
 const state=v=>{busy=v;save.disabled=v;$('reload').disabled=v;cancel.disabled=v;date.disabled=v;start.disabled=v;end.disabled=v;for(const b of list.querySelectorAll('button'))b.disabled=v;};
 function reset(){edit=null;$('form-title').textContent='新規シフトを提出';save.textContent='シフトを提出する';cancel.hidden=true;date.value=today||'';start.value='12:00';end.value='20:00';}
 function beginEdit(s){edit=s.id;$('form-title').textContent='シフトを編集';save.textContent='変更を保存する';cancel.hidden=false;date.value=s.work_date;start.value=s.start_time;end.value=s.end_time;form.scrollIntoView({block:'start'});}
 function render(data){
  if(!data||typeof data.name!=='string'||!Array.isArray(data.shifts)||!data.today||!data.last_date)throw Error('出勤情報を確認できません');
  $('cast-name').textContent=data.name+' さん';today=data.today;date.min=today;date.max=data.last_date;reset();list.replaceChildren();
  for(const s of data.shifts){
   const item=doc.createElement('section'),label=doc.createElement('p');
   label.textContent=s.work_date+' '+s.start_time+'〜'+(s.end_time<s.start_time?'翌':'')+s.end_time;item.append(label);
   if(s.can_edit){const b=doc.createElement('button'),d=doc.createElement('button');b.type=d.type='button';b.textContent='編集';d.textContent='削除';b.onclick=()=>{if(!busy)beginEdit(s)};d.onclick=async()=>{if(!busy&&confirmAction('このシフトを削除しますか？'))await mutate('cast_shift_delete',{p_shift_id:s.id},'削除しました。');};item.append(b,d);}
   else{const p=doc.createElement('p');p.textContent='変更・削除は店長へLINEで連絡';item.append(p);}
   list.append(item);
  }
  if(!data.shifts.length)list.textContent='登録済みシフトはありません。';
  panel.hidden=false;
 }
 async function load(message=''){
  const n=++revision;state(true);
  try{const data=await rpc('cast_shift_summary');if(n!==revision)return;render(data);notice.textContent=message||'シフトを確認・提出できます。';}
  catch(e){if(n===revision){panel.hidden=true;notice.textContent=e.message||'専用URLを確認できません。';}}
  finally{if(n===revision)state(false);}
 }
 async function mutate(name,args,message){
  state(true);notice.textContent='保存中…';
  try{const saved=await rpc(name,args);if(!saved)throw Error('保存を確認できません。');await load(message);}
  catch(e){notice.textContent=e.message||'保存できませんでした。';state(false);}
 }
 form.onsubmit=async e=>{e.preventDefault();if(busy||!form.reportValidity())return;if(start.value===end.value){notice.textContent='開始・終了時刻を変えてください。';return;}if(!confirmAction('このシフトを公開しますか？'))return;await mutate('cast_shift_save',{p_shift_id:edit,p_work_date:date.value,p_start_time:start.value,p_end_time:end.value},edit?'変更しました。':'シフトを提出・公開しました。');};
 cancel.onclick=reset;$('reload').onclick=()=>load();return load();
}
if(typeof document!=='undefined'){
 const token=parseToken(location.hash);
 if(!token)document.getElementById('notice').textContent='専用URLが無効です。店長に再発行を依頼してください。';
 else mountShiftPage(document,makeShiftRpc(token));
}
