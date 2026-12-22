import {parseToken,makeShiftRpc} from './cast-shift.mjs';
export async function compressPhoto(file){
 if(!file||file.size>20*1024*1024)throw Error('20MB以内の写真を選択してください。');
 const url=URL.createObjectURL(file);
 try{
  const img=new Image();img.src=url;await img.decode();
  if(!img.naturalWidth||!img.naturalHeight)throw Error('写真を読み込めません。');
  const canvas=document.createElement('canvas'),ctx=canvas.getContext('2d');
  for(const size of [1200,1000,800,640,480]){
   const scale=Math.min(1,size/Math.max(img.naturalWidth,img.naturalHeight));
   canvas.width=Math.max(1,Math.round(img.naturalWidth*scale));canvas.height=Math.max(1,Math.round(img.naturalHeight*scale));
   ctx.fillStyle='#fff';ctx.fillRect(0,0,canvas.width,canvas.height);ctx.drawImage(img,0,0,canvas.width,canvas.height);
   for(const quality of [.85,.72,.58]){
    const blob=await new Promise(resolve=>canvas.toBlob(resolve,'image/jpeg',quality));
    if(blob&&blob.size<=153600)return await new Promise((resolve,reject)=>{const reader=new FileReader();reader.onload=()=>resolve(reader.result);reader.onerror=reject;reader.readAsDataURL(blob);});
   }
  }
  throw Error('写真を圧縮できません。別の写真を選択してください。');
 }finally{URL.revokeObjectURL(url);}
}
export function mountPortal(doc,rpc,confirmAction=window.confirm.bind(window),compress=compressPhoto){
 const $=id=>doc.getElementById(id),tabs=[...doc.querySelectorAll('#portal-tabs button')],rewardTotals=$('reward-totals'),rewardList=$('reward-list'),rewardStatus=$('reward-status'),diaryStatus=$('diary-status'),diaryList=$('diary-list'),form=$('diary-form'),photo=$('diary-photo'),preview=$('diary-preview'),title=$('diary-title'),body=$('diary-body');
 let page='shift-page',rev=0,diaryRev=0,edit=null,photoData=null,busy=false,photoBusy=false,offset=0;
 const yen=n=>'¥'+Number(n||0).toLocaleString('ja-JP');
 function node(tag,content){const el=doc.createElement(tag);el.textContent=content;return el;}
 function switchPage(next){
  if(busy||photoBusy)return;
  page=next;for(const b of tabs){const on=b.dataset.page===page;b.setAttribute('aria-pressed',String(on));$(b.dataset.page).hidden=!on;}
  if(page==='reward-page')loadRewards();else{rev++;rewardTotals.replaceChildren();rewardList.replaceChildren();rewardStatus.textContent='';}
  if(page==='diary-page')loadDiary();else diaryRev++;
 }
 async function loadRewards(){
  const n=++rev;rewardStatus.textContent='読み込み中…';rewardTotals.replaceChildren();rewardList.replaceChildren();
  try{
   const r=await rpc('cast_portal_rewards');if(n!==rev||page!=='reward-page')return;
   if(!r||!Array.isArray(r.records))throw Error('報酬情報を確認できません。');
   for(const [name,key] of [['本日','today_total'],['今月','month_total'],['累計','total'],['未払い','unpaid'],['支払い済み','paid']]){
    const item=doc.createElement('div');item.className='reward-total';item.append(node('span',name),node('strong',yen(r[key])));rewardTotals.append(item);
   }
   for(const r1 of r.records){
    const item=doc.createElement('div');item.className='portal-record';item.append(node('strong',r1.service_date+'　'+yen(r1.amount)),node('p',r1.status==='paid'?'支払い済み':r1.status==='unpaid'?'未払い':'状態確認中'));rewardList.append(item);
   }
   if(!r.records.length)rewardList.textContent='確定済み報酬はありません。';
   rewardStatus.textContent='店長が確定した報酬を表示しています。';
  }catch(e){if(n===rev)rewardStatus.textContent=e.message||'報酬を確認できません。';}
 }
 function resetDiary(){edit=null;photoData=null;form.reset();preview.hidden=true;preview.removeAttribute('src');$('diary-heading').textContent='写メ日記の投稿';$('diary-save').textContent='投稿して公開';$('diary-cancel').hidden=true;photo.required=true;}
 function setBusy(v){busy=v;for(const b of [...tabs,...form.querySelectorAll('button,input,textarea'),$('diary-more'),$('diary-refresh'),...diaryList.querySelectorAll('button')])b.disabled=v; $('diary-save').disabled=v||photoBusy;}
 function beginEdit(r){resetDiary();edit=r.id;title.value=r.title;body.value=r.body||'';photo.required=false;$('diary-heading').textContent='写メ日記の編集';$('diary-save').textContent='変更を公開';$('diary-cancel').hidden=false;diaryStatus.textContent='写真を変えない場合は選択しなくて大丈夫です。';form.scrollIntoView({block:'start'});}
 async function loadDiary(append=false,message=''){
  const n=++diaryRev;if(!append){offset=0;diaryList.replaceChildren();}diaryStatus.textContent=message||'読み込み中…';$('diary-more').hidden=true;
  try{
   const records=await rpc('cast_portal_diary_list',{p_offset:offset});if(n!==diaryRev||page!=='diary-page')return;
   if(!Array.isArray(records))throw Error('日記を確認できません。');
   for(const r of records.slice(0,20)){
    const item=doc.createElement('div');item.className='portal-record';const d=node('p',new Date(r.posted_at).toLocaleString('ja-JP',{timeZone:'Asia/Tokyo'}));item.append(d,node('strong',r.title),node('p',r.body||''));
    const e=node('button','編集'),hide=node('button','公開を取り消す');e.type=hide.type='button';hide.className='secondary';e.onclick=()=>{if(!busy&&!photoBusy)beginEdit(r)};hide.onclick=async()=>{if(busy||photoBusy||!confirmAction('この日記を非公開にしますか？'))return;setBusy(true);try{if(!await rpc('cast_portal_diary_hide',{p_id:r.id}))throw Error('処理を確認できません。');if(edit===r.id)resetDiary();await loadDiary(false,'公開を取り消しました。');}catch(err){diaryStatus.textContent=err.message;}finally{setBusy(false);}};item.append(e,hide);diaryList.append(item);
   }
   offset+=Math.min(records.length,20);$('diary-more').hidden=records.length<=20;if(!offset)diaryList.textContent='公開中の日記はありません。';diaryStatus.textContent=message||'日記を投稿できます。';
  }catch(e){if(n===diaryRev)diaryStatus.textContent=(message?message+'\n':'')+(e.message||'日記を確認できません。');}
 }
 photo.onchange=async()=>{photoData=null;preview.hidden=true;preview.removeAttribute('src');if(!photo.files.length)return;photoBusy=true;setBusy(true);diaryStatus.textContent='写真を準備中…';try{photoData=await compress(photo.files[0]);preview.src=photoData;preview.hidden=false;diaryStatus.textContent='写真を選択しました。';}catch(e){photo.value='';diaryStatus.textContent=e.message||'この写真を読み込めません。JPEGまたはPNGでお試しください。';}finally{photoBusy=false;setBusy(false);}};
 form.onsubmit=async e=>{
  e.preventDefault();if(busy||photoBusy||!form.reportValidity())return;
  if(!edit&&!photoData){diaryStatus.textContent='写真を選択してください。';return;}
  if(!confirmAction('この日記をお客様向けサイトに公開しますか？'))return;
  setBusy(true);diaryStatus.textContent='公開中…';
  try{const saved=await rpc('cast_portal_diary_save',{p_id:edit,p_title:title.value,p_body:body.value,p_photo:photoData});if(!saved?.id)throw Error('公開を確認できません。');resetDiary();await loadDiary(false,'日記を公開しました。');}
  catch(e){diaryStatus.textContent=e.message||'公開できませんでした。';}finally{setBusy(false);}
 };
 for(const b of tabs)b.onclick=()=>switchPage(b.dataset.page);
 $('reward-refresh').onclick=loadRewards;$('diary-refresh').onclick=()=>loadDiary();$('diary-more').onclick=()=>loadDiary(true);$('diary-cancel').onclick=resetDiary;resetDiary();
}
if(typeof document!=='undefined'){const token=parseToken(location.hash);if(token)mountPortal(document,makeShiftRpc(token));}
