export function mountCustomerArrival(doc,rpc){
 const panel=doc.getElementById('arrival-panel'),status=doc.getElementById('arrival-status'),button=doc.getElementById('arrival-send'),retry=doc.getElementById('arrival-refresh');
 let generation=0,active=false,busy=false,timer=null;
 const pause=()=>{generation++;active=false;clearTimeout(timer);panel.hidden=true;status.textContent='';button.hidden=true;button.disabled=true;retry.disabled=true;};
 function display(data){
  if(!data||!['available','unavailable','arrived','acknowledged','cancelled'].includes(data.state))throw Error('Invalid status');
  if(data.state==='cancelled'){pause();return;}
  const message={available:'指定場所に到着したら、下のボタンを押してください。',unavailable:'到着連絡は予約開始30分前から可能です。時間外の場合は店舗へご連絡ください。',arrived:'到着連絡を担当キャストに送りました。確認をお待ちください。',acknowledged:'担当キャストが到着を確認しました。'}[data.state];
  status.textContent=message;
  button.hidden=data.state!=='available'||data.can_arrive!==true;button.disabled=button.hidden;
 }
 async function update(submit=false){
  if(!active||busy)return;
  const rev=generation;busy=true;clearTimeout(timer);button.disabled=true;retry.disabled=true;
  if(submit)status.textContent='到着連絡を送信しています…';
  try{const data=await rpc(submit?'customer_report_arrival':'customer_arrival_status');if(rev===generation&&active)display(data);}
  catch{if(rev===generation&&active){button.hidden=true;status.textContent=submit?'送信結果を確認できません。最新の状況を確認してから再試行してください。':'到着連絡の状況を確認できません。もう一度読み込んでください。';}}
  finally{busy=false;if(active){retry.disabled=false;clearTimeout(timer);timer=setTimeout(()=>update(),rev===generation?10000:0);}}
 }
 button.onclick=()=>{if(active&&!busy&&!button.hidden&&window.confirm('指定場所に到着しましたか？ 担当キャストに連絡します。'))update(true);};
 retry.onclick=()=>update();
 doc.addEventListener('visibilitychange',()=>{if(!doc.hidden&&active)update();});
 function start(){pause();active=true;panel.hidden=false;status.textContent='到着連絡の状況を確認しています…';update();}
 return {start,pause};
}
