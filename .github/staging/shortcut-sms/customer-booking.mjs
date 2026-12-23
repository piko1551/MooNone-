import {pageUrl, readBookingToken} from './booking-link.mjs';
import {API_ORIGIN, PUBLIC_KEY} from './release-config.mjs';
const el = id => document.getElementById(id);
const notice=el('notice'),details=el('details'),actions=el('actions'),cancel=el('cancel'),reload=el('reload'),booking=el('booking');
const panel=el('change-panel'),open=el('change-open'),fields=el('change-fields'),date=el('change-date'),slot=el('change-time'),save=el('change-save'),back=el('change-back'),discountLimit=el('discount-limit');
const controls=[cancel,reload,open,date,slot,save,back];
const token=readBookingToken(location.hash);
let api,pending=false,mayCancel=false,mayChange=false,invalidated=false,available=[],currentSummary=null;
const smsPanel=el('store-notice'),smsLink=el('store-sms'),smsHint=el('store-sms-hint');
const STORE_SMS="07055755034";
const abort=new AbortController();
const yen=value=>Number.isFinite(Number(value))&&value!==null?Number(value).toLocaleString('ja-JP')+'円':'未記録';
const time=(value,offset)=>(Number(offset||0)?'翌日 ':'')+String(value||'').slice(0,5);
const minuteText=m=>(m>=1440?'翌日 ':'')+String(Math.floor(m%1440/60)).padStart(2,'0')+':'+String(m%60).padStart(2,'0');
function show(message){if(!invalidated)notice.textContent=message;}
function clearOptions(){available=[];fields.hidden=true;open.hidden=false;date.replaceChildren();slot.replaceChildren();}
function clearActions(){mayCancel=mayChange=false;actions.hidden=panel.hidden=true;clearOptions();}
function clearSms(){smsPanel.hidden=true;smsLink.removeAttribute('href');}
function bookingTime(data){return String(data.work_date)+' '+time(data.start_time,data.start_day_offset);}
function notifyStore(kind,after,before=null,launch=false){
  if(invalidated||!after||after.status!=='confirmed')return;
  const cancelRequest=kind==='cancel';
  const lines=[
    cancelRequest?'【MOONone キャンセル申請】':'【MOONone 予約日時変更】',
    '', 'お名前（ニックネーム可）：', '',
    'キャスト：'+String(after.therapist_name??''),
    ...(cancelRequest?['予約日時：'+bookingTime(after)]:['変更前：'+bookingTime(before),'変更後：'+bookingTime(after)]),
    'コース：'+String(after.course_minutes)+'分',
    cancelRequest?'サイトからキャンセルを申請しました（店舗の承認待ちです）。':'サイトで予約日時を変更しました。',
    '', 'お名前をご記入のうえ、送信してください。'
  ];
  const ios=/iPad|iPhone|iPod/.test(navigator.userAgent)||(navigator.platform==='MacIntel'&&navigator.maxTouchPoints>1);
  const href='sms:'+STORE_SMS+(ios?'&':'?')+'body='+encodeURIComponent(lines.join('\n'));
  smsLink.href=href;
  smsHint.textContent='店舗に'+(cancelRequest?'キャンセル申請':'日時変更')+'を連絡するSMSです。内容とお名前を確認して送信してください。SMSは自動送信されません。';
  smsPanel.hidden=false;
  if(launch){try{location.href=href}catch{/* Manual link remains available. */}}
}
function clearBooking(){clearActions();clearSms();currentSummary=null;details.hidden=true;booking.replaceChildren();}
function invalidate(){
  invalidated=true;abort.abort();clearBooking();reload.hidden=true;
  controls.forEach(b=>b.disabled=true);
  notice.textContent='予約内容を確認しています…';location.reload();
}
window.addEventListener('hashchange',invalidate);
window.addEventListener('pageshow',event=>{if(event.persisted)invalidate();});
function item(label,value){
  const dt=document.createElement('dt'),dd=document.createElement('dd');
  dt.textContent=label;dd.textContent=String(value??'未記録');booking.append(dt,dd);
}
function render(data){
  if(invalidated)return;
  if(!data||!['confirmed','cancelled'].includes(data.status))throw new Error('Invalid summary');
  clearBooking();
  if(data.status==='cancelled'){show('キャンセルが完了しました。');return;}
  const state=data.cancellation_state;
  if(!['none','pending','rejected'].includes(state))throw new Error('Invalid state');
  show(state==='pending'?'キャンセル申請中です。店舗の承認をお待ちください。':
    state==='rejected'?'キャンセルは承認されませんでした。ご予約は有効です。':'ご予約が確定しています。');
  item('営業日',data.work_date);
  item('お時間',time(data.start_time,data.start_day_offset)+' 〜 '+time(data.end_time,data.end_day_offset));
  item('担当',data.therapist_name);item('コース',data.course_minutes+'分');item('オイル',data.oil_type);
  const discount=Number(data.discount_amount||0);
  if(discount>0&&data.total_amount!=null){item('割引前合計',yen(data.total_amount));item('割引','−'+yen(discount));item('お支払い予定額',yen(Number(data.total_amount)-discount));}
  else item('お支払い予定額',yen(data.total_amount));
  details.hidden=false;
  mayCancel=data.can_request_cancel===true&&state!=='pending';
  mayChange=data.can_change===true&&state!=='pending';
  currentSummary=data;
  actions.hidden=!mayCancel;panel.hidden=!mayChange;discountLimit.hidden=!(discount>0);
  if(state==='pending')notifyStore('cancel',data);
}
async function rpc(name,args={}){
  if(invalidated)throw new Error('Link changed');
  const response=await fetch(api.origin+'/rest/v1/rpc/'+name,{
    method:'POST',headers:{apikey:api.key,Authorization:'Bearer '+api.key,'Content-Type':'application/json'},
    body:JSON.stringify({...args,p_token:token}),cache:'no-store',credentials:'omit',redirect:'error',
    referrerPolicy:'no-referrer',signal:abort.signal
  });
  if(!response.ok)throw new Error('Unavailable');
  const data=await response.json();
  if(invalidated)throw new Error('Link changed');
  return data;
}
function selected(){
  if(!date.value||slot.value==='')return undefined;
  return available.find(x=>x.work_date===date.value&&String(x.start_minute)===slot.value);
}
function lock(value){
  pending=value;controls.forEach(b=>b.disabled=value||invalidated);
  if(!value&&!invalidated){slot.disabled=!date.value;save.disabled=!selected();}
}
async function refresh(){
  if(pending||invalidated)return;
  lock(true);clearBooking();
  try{render(await rpc('customer_booking_summary'));}
  catch{clearBooking();show('予約を確認できません。URLをご確認いただくか、店舗へお問い合わせください。');}
  finally{lock(false);}
}
cancel.addEventListener('click',async()=>{
  if(pending||invalidated||!mayCancel||!window.confirm('キャンセルを確定しますか？ この操作は取り消せません。'))return;
  const previous=currentSummary;
  lock(true);clearActions();clearSms();
  try{
    const result=await rpc('customer_request_booking_cancellation');
    if(result?.status!=='cancelled'||result.cancellation_state!=='approved')throw new Error('Unexpected');
    render({status:'cancelled'});
    // The cancellation itself is already complete. Opening a draft is optional.
    if(typeof result.notice_code==='string'&&/^[0-9a-f]{32}$/.test(result.notice_code)){
      const ios=/iPad|iPhone|iPod/.test(navigator.userAgent)||(navigator.platform==='MacIntel'&&navigator.maxTouchPoints>1);
      smsLink.href='sms:'+STORE_SMS+(ios?'&':'?')+'body='+encodeURIComponent('【MOONone キャンセル完了通知】\n通知コード：'+result.notice_code);
      smsHint.textContent='キャンセルは完了済みです。店舗からの確認SMSをご希望の場合は、このSMSを送信してください。';
      smsPanel.hidden=false;
      try{location.href=smsLink.href}catch{/* Manual link remains available. */}
    }
  }catch{show('キャンセル結果を確認できません。最新の状況を確認してください。');}
  finally{lock(false);}
});
function option(parent,value,label){const o=document.createElement('option');o.value=value;o.textContent=label;parent.append(o);}
function updateTimes(){
  slot.replaceChildren();option(slot,'','時間を選択');
  for(const item of available.filter(x=>x.work_date===date.value))option(slot,String(item.start_minute),minuteText(item.start_minute));
  lock(false);
}
function normalizeSlots(data){
  if(!Array.isArray(data)||data.length>1344)throw new Error('Invalid slots');
  const result=[],seen=new Set();
  for(const item of data){
    if(!item||typeof item.work_date!=='string'||!/^\d{4}-\d{2}-\d{2}$/.test(item.work_date)||
      !Number.isInteger(item.start_minute)||item.start_minute<0||item.start_minute>=2880||item.start_minute%15!==0)throw new Error('Invalid slot');
    const key=item.work_date+':'+item.start_minute;
    if(!seen.has(key)){result.push({work_date:item.work_date,start_minute:item.start_minute});seen.add(key);}
  }
  return result.sort((a,b)=>a.work_date.localeCompare(b.work_date)||a.start_minute-b.start_minute);
}
open.addEventListener('click',async()=>{
  if(pending||invalidated||!mayChange)return;
  lock(true);clearOptions();
  try{
    available=normalizeSlots(await rpc('customer_booking_change_slots'));
    if(!available.length){show('現在変更可能な日時はありません。元のご予約は維持されています。');return;}
    option(date,'','日付を選択');
    for(const day of [...new Set(available.map(x=>x.work_date))])option(date,day,day);
    option(slot,'','時間を選択');
    fields.hidden=false;open.hidden=true;
    show('新しい日時を選択してください。');
  }catch{clearBooking();show('変更可能な日時を取得できません。最新の状況を確認してください。');}
  finally{lock(false);}
});
date.addEventListener('change',()=>{if(!pending&&!invalidated)updateTimes();});
slot.addEventListener('change',()=>{if(!pending&&!invalidated)lock(false);});
back.addEventListener('click',()=>{if(!pending&&!invalidated){clearOptions();show('現在のご予約は変更されていません。');}});
save.addEventListener('click',async()=>{
  const target=selected();
  if(pending||invalidated||!mayChange||!target||!window.confirm(target.work_date+' '+minuteText(target.start_minute)+' に変更しますか？'))return;
  const previous=currentSummary;
  lock(true);clearBooking();
  try{
    const response=await rpc('customer_change_booking',{p_work_date:target.work_date,p_start_minute:target.start_minute});
    if(response?.status!=='confirmed'||response.work_date!==target.work_date||response.start_minute!==target.start_minute)throw new Error('Uncertain');
    const current=await rpc('customer_booking_summary');
    render(current);
    const start=String(current.start_time||'').split(':');
    const currentMinute=Number(current.start_day_offset||0)*1440+Number(start[0])*60+Number(start[1]);
    if(current.status==='confirmed'&&current.work_date===target.work_date&&currentMinute===target.start_minute){
      show('予約日時を変更しました。');
      if(typeof response.notice_code==='string'&&/^[0-9a-f]{32}$/.test(response.notice_code)){
        const ios=/iPad|iPhone|iPod/.test(navigator.userAgent)||(navigator.platform==='MacIntel'&&navigator.maxTouchPoints>1);
        smsLink.href='sms:'+STORE_SMS+(ios?'&':'?')+'body='+encodeURIComponent('【MOONone 日時変更完了通知】\n通知コード：'+response.notice_code);
        smsHint.textContent='日時変更は完了済みです。店舗からの確認SMSをご希望の場合は、このSMSを送信してください。';
        smsPanel.hidden=false;
        try{location.href=smsLink.href}catch{/* Manual link remains available. */}
      }else notifyStore('change',current,previous,true);
    }
    else show('最新の予約状況をご確認ください。');
  }catch{clearBooking();show('変更結果を確認できません。最新の状況を確認してください。');}
  finally{lock(false);}
});
reload.addEventListener('click',refresh);
async function start(){
  try{
    pageUrl(location.href);if(!token)throw Error('Invalid link');
    if(invalidated)return;
    api={origin:API_ORIGIN,key:PUBLIC_KEY};reload.hidden=false;await refresh();
  }catch{show('予約を確認できません。URLをご確認いただくか、店舗へお問い合わせください。');}
}
start();

