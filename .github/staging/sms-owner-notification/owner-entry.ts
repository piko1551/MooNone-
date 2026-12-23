// Owner-only test deployment. Never enables the public booking API.
import {createVonage} from './vonage.mjs';
import {createBookingService} from './booking-service.mjs';
import {createOwnerGateway} from './owner-gateway.mjs';
import {createOwnerNotification} from './owner-notification.mjs';
const env=(key:string)=>Deno.env.get(key)||'';
const url=env('SUPABASE_URL');
const serviceKey=env('SUPABASE_SERVICE_ROLE_KEY');
const publicKey='sb_publishable_igzTN5OBfVqmLikU_FMV1g_cdKLOO-P'; // Public browser key, no privileged access.
const apiKey=env('MOONONE_SMS_API_KEY'),apiSecret=env('MOONONE_SMS_API_SECRET'),owner=env('MOONONE_SMS_OWNER_PHONE');
const enabled=Boolean(url&&serviceKey&&apiKey&&apiSecret&&owner);
const rpc=async (name:string,args:Record<string,unknown>)=>{
  const res=await fetch(url+'/rest/v1/rpc/'+name,{method:'POST',redirect:'error',headers:{apikey:serviceKey,Authorization:'Bearer '+serviceKey,'Content-Type':'application/json'},body:JSON.stringify(args),signal:AbortSignal.timeout(12000)});
  const raw=await res.text(),data=raw?JSON.parse(raw):null;
  if(!res.ok){if(data?.message==='SMS request limit')throw Error('RATE_LIMIT');throw Error('RPC_FAILED');}
  return data;
};
// PostgREST authenticates the supplied user JWT and evaluates the existing admin membership RPC.
const verifyAdmin=async (authorization:string)=>{
  const res=await fetch(url+'/rest/v1/rpc/is_admin',{method:'POST',redirect:'error',headers:{apikey:publicKey,Authorization:authorization,'Content-Type':'application/json'},body:'{}',signal:AbortSignal.timeout(8000)});
  return res.ok&&await res.json()===true;
};
const provider=enabled?createVonage({apiKey,apiSecret}):null;
// Separate opt-in preserves the previous owner test when unset. Never connect this to public booking.
const notifyOwner=enabled&&env('MOONONE_SMS_OWNER_NOTICE_ENABLED')==='true'
  ?createOwnerNotification({rpc,provider,ownerPhone:owner,enabled:true}):async()=>{};
const service=provider?createBookingService({rpc,provider,notifyOwner}):null;
Deno.serve(createOwnerGateway({service,ownerPhone:owner,verifyAdmin,allowedOrigin:'https://piko1551.github.io',enabled}));
