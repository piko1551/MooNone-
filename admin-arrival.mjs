export function mountAdminArrivals(root,rpc){
 if(!root)return;
 const d=root.ownerDocument,header=d.createElement('h3'),status=d.createElement('p'),list=d.createElement('div'),reload=d.createElement('button');
 header.textContent='到着連絡';status.setAttribute('role','status');reload.type='button';reload.className='alt';reload.textContent='到着状況を更新';root.replaceChildren(header,status,list,reload);
 let busy=false,timer=null;
 async function load(){
  if(busy||!root.isConnected)return;
  busy=true;clearTimeout(timer);reload.disabled=true;
  try{
   const {data,error}=await rpc('admin_arrival_list');if(error||!Array.isArray(data))throw Error('Unavailable');if(!root.isConnected)return;
   list.replaceChildren();
   for(const r of data){const row=d.createElement('p');row.textContent=(r.therapist_name||'担当未設定')+' ／ '+(r.customer_name||'お名前未登録')+' ／ '+r.work_date+' '+(Number(r.start_day_offset)?'翌日 ':'')+String(r.start_time).slice(0,5)+' ／ '+(r.acknowledged_at?'キャスト確認済み':'未確認');list.append(row);}
   if(!data.length)list.textContent='到着連絡はありません。';status.textContent='最新の状況';
  }catch{list.replaceChildren();status.textContent='到着状況を取得できません。';}
  finally{busy=false;reload.disabled=false;if(root.isConnected)timer=setTimeout(load,10000);}
 }
 reload.onclick=load;load();
}
