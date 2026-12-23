import { createHttpGateway } from './http-gateway.mjs';
import { normalizeMobile } from './vonage.mjs';
// Test mode is not public: require a live administrator JWT on every POST.
export function createOwnerGateway({service,ownerPhone,verifyAdmin,allowedOrigin,enabled=false}) {
  const owner=enabled?normalizeMobile(ownerPhone):null;
  const restricted={
    async start(input,ip){
      if(normalizeMobile(input.phone)!==owner)throw Error('OWNER_ONLY');
      return service.start(input,ip);
    },
    check:(...args)=>service.check(...args),status:(...args)=>service.status(...args),
  };
  const handler=createHttpGateway({service:restricted,allowedOrigin,resolveTrustedIp:()=> '203.0.113.254',enabled});
  return async req=>{
    if(req.method!=='POST'||req.headers.get('origin')!==allowedOrigin||!enabled)return handler(req);
    const auth=req.headers.get('authorization')??'';
    let ok=false;
    if(/^Bearer [A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/.test(auth)&&auth.length<=8192){
      try{ok=await verifyAdmin(auth)===true;}catch{/* fail closed */}
    }
    if(!ok)return new Response(JSON.stringify({error:'admin_required'}),{status:403,headers:{'Content-Type':'application/json; charset=utf-8','Access-Control-Allow-Origin':allowedOrigin,'Vary':'Origin','Cache-Control':'no-store','X-Content-Type-Options':'nosniff'}});
    return handler(req);
  };
}
