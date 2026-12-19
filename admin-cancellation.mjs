// Authenticated administrator cancellation panel.
import {pageUrl} from './booking-link.mjs';

function node(tag,text,cls) {
  const e=document.createElement(tag);
  if(text!==undefined) e.textContent=text;
  if(cls) e.className=cls;
  return e;
}
function time(value,offset) {
  return (Number(offset||0)?'翌日 ':'')+String(value||'').slice(0,5);
}
function requested(value) {
  const d=new Date(value);
  return Number.isFinite(d.getTime())?new Intl.DateTimeFormat('ja-JP',{
    timeZone:'Asia/Tokyo',month:'numeric',day:'numeric',hour:'2-digit',minute:'2-digit'
  }).format(d):'日時不明';
}
export function mountCancellationPanel(root,{rpc,loadReservations,onReviewed=()=>{}}) {
  pageUrl(location.href);
  if(typeof rpc!=='function'||typeof loadReservations!=='function') throw new Error('Missing authenticated adapter');
  const heading=node('h2','キャンセル申請');
  const notice=node('p','申請を確認しています…','notice');
  notice.setAttribute('role','status');notice.setAttribute('aria-live','polite');
  const refresh=node('button','一覧を更新','secondary');refresh.type='button';
  const list=node('div');list.id='cancellation-list';
  root.replaceChildren(heading,notice,refresh,list);
  let busy=false, rows=[];
  function lock(value) {
    busy=value;refresh.disabled=value;
    for(const button of list.querySelectorAll('button')) button.disabled=value;
  }
  async function readRows(){
    // Server authorization is mandatory; never use service-role keys in the client.
    const {data,error}=await rpc('admin_list_customer_cancellation_requests');
    if(error||!Array.isArray(data)) throw new Error('Requests unavailable');
    if(!data.length)return [];
    const ids=data.map(r=>String(r.reservation_id));
    if(ids.some(id=>!id||id==='undefined'||id==='null')) throw new Error('Invalid request');
    const reservations=await loadReservations(ids);
    if(!Array.isArray(reservations)) throw new Error('Reservation details unavailable');
    const map=new Map(reservations.map(r=>[String(r.id),r]));
    return data.map(req=>({req,booking:map.get(String(req.reservation_id))}));
  }
  function render(){
    list.replaceChildren();
    if(!rows.length){list.append(node('p','未処理のキャンセル申請はありません。'));return;}
    for(const row of rows){
      const card=node('article',undefined,'request');
      const r=row.booking;
      if(!r){
        card.append(node('p','予約詳細を確認できません。一覧を更新してください。'));
        list.append(card);continue;
      }
      card.append(node('h3',r.customer_name||'名前未登録'),
        node('p',String(r.work_date||'')+'　'+time(r.start_time,r.start_day_offset)+' 〜 '+time(r.end_time,r.end_day_offset)),
        node('p','担当：'+String(r.therapist_name||'未登録')+' ／ '+String(r.course_minutes||'—')+'分'),
        node('p','申請日時：'+requested(row.req.requested_at)));
      const approve=node('button','承認して予約枠を解放','approve');
      const reject=node('button','却下して予約を維持','secondary');
      approve.type=reject.type='button';
      approve.disabled=reject.disabled=busy;
      approve.addEventListener('click',()=>decide(row,true));
      reject.addEventListener('click',()=>decide(row,false));
      card.append(approve,reject);list.append(card);
    }
  }
  async function reload(){
    if(busy)return;
    lock(true);rows=[];list.replaceChildren();notice.textContent='申請を確認しています…';
    try{rows=await readRows();render();notice.textContent=rows.length+'件の未処理申請';}
    catch{notice.textContent='申請を取得できません。管理者権限と接続を確認してください。';}
    finally{lock(false);}
  }
  async function decide(row,approve){
    if(busy||!rows.includes(row)||!row.booking)return;
    if(!window.confirm(approve?'キャンセルを承認しますか？ 予約枠が解放されます。':'キャンセルを却下しますか？ 元の予約は維持されます。'))return;
    lock(true);
    const id=String(row.req.reservation_id),expected=approve?'approved':'rejected';
    try{
      const {data,error}=await rpc('admin_review_customer_cancellation',{p_reservation_id:id,p_approve:approve});
      if(error||data?.cancellation_state!==expected)throw new Error('Decision uncertain');
      rows=rows.filter(x=>x!==row);render();
      const message=approve?'承認しました。予約枠が解放されました。':'却下しました。予約は維持されています。';
      notice.textContent=message;
      try{await onReviewed(id,expected);rows=await readRows();render();}
      catch{notice.textContent=message+' 一覧の再取得に失敗しました。更新してください。';}
    }catch{
      // A lost response may still have committed. Require fresh state before another decision.
      rows=[];list.replaceChildren();
      notice.textContent='処理結果を確認できません。一覧を更新して最新の状態を確認してください。';
    }finally{lock(false);}
  }
  refresh.addEventListener('click',reload);
  return {reload};
}

// Adapter for the existing admin page. It uses its authenticated client and does
// not create a new session, expose credentials or write to reservations directly.
export function createAdminCancellationAdapter(sb,therapistName,onReviewed){
  if(typeof therapistName!=='function')throw new Error('Missing therapist lookup');
  return {
    rpc:(name,args)=>sb.rpc(name,args),
    loadReservations:async ids=>{
      const {data,error}=await sb.from('reservations')
        .select('id,customer_name,therapist_id,work_date,start_time,end_time,start_day_offset,end_day_offset,course_minutes')
        .in('id',ids);
      if(error||!Array.isArray(data))throw new Error('Cannot read reservations');
      return data.map(r=>({...r,therapist_name:therapistName(r.therapist_id)}));
    },
    onReviewed
  };
}
