// Public HTTP boundary. No provider keys, database service keys, or private tokens in responses.
const MAX_BODY=4096;
const id=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
async function readBody(req){
  if(!/^application\/json(?:\s*;|$)/i.test(req.headers.get('content-type')??''))throw Error('INVALID_BODY');
  if(Number(req.headers.get('content-length')??0)>MAX_BODY)throw Error('INVALID_BODY');
  if(!req.body)throw Error('INVALID_BODY');
  const reader=req.body.getReader();let size=0,chunks=[];
  for(;;){const {done,value}=await reader.read();if(done)break;size+=value.byteLength;if(size>MAX_BODY){await reader.cancel();throw Error('INVALID_BODY');}chunks.push(value);}
  const bytes=new Uint8Array(size);let offset=0;for(const c of chunks){bytes.set(c,offset);offset+=c.length;}
  const b=JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(bytes));
  if(!b||Array.isArray(b)||typeof b!=='object')throw Error('INVALID_BODY');return b;
}
const allowedKeys=(o,keys)=>Object.keys(o).every(k=>keys.includes(k));
const validStart=b=>allowedKeys(b,['action','phone','name','therapist','date','time','minutes','oil','coupon'])&&
  typeof b.phone==='string'&&b.phone.length<=32&&typeof b.name==='string'&&b.name.trim().length>=1&&b.name.length<=80&&
  typeof b.therapist==='string'&&b.therapist.length>=1&&b.therapist.length<=100&&typeof b.date==='string'&&/^\d{4}-\d{2}-\d{2}$/.test(b.date)&&
  typeof b.time==='string'&&/^(?:[01]\d|2[0-3]):[0-5]\d$/.test(b.time)&&[60,70,90,120,150].includes(b.minutes)&&
  ['ノーマルオイル','ディープオイル','極みオイル'].includes(b.oil)&&(b.coupon==null||typeof b.coupon==='string'&&b.coupon.length<=100);
export function createHttpGateway({service,allowedOrigin,resolveTrustedIp,enabled=false}){
  if(!allowedOrigin||typeof resolveTrustedIp!=='function')throw Error('CONFIGURATION_REQUIRED');
  return async function handler(req){
    const origin=req.headers.get('origin');
    const headers={'Cache-Control':'no-store','Content-Type':'application/json; charset=utf-8','Vary':'Origin','X-Content-Type-Options':'nosniff'};
    if(origin===allowedOrigin)Object.assign(headers,{'Access-Control-Allow-Origin':allowedOrigin,'Access-Control-Allow-Methods':'POST, OPTIONS','Access-Control-Allow-Headers':'apikey, authorization, content-type'});
    const reply=(status,data)=>new Response(JSON.stringify(data),{status,headers});
    if(origin!==allowedOrigin)return reply(403,{error:'not_allowed'});
    if(req.method==='OPTIONS')return new Response(null,{status:204,headers});
    if(req.method!=='POST')return reply(405,{error:'not_allowed'});
    if(!enabled)return reply(503,{error:'unavailable'});
    let b;try{b=await readBody(req);}catch{return reply(400,{error:'invalid_request'});}
    try{
      if(b.action==='start'&&validStart(b)){
        const ip=await resolveTrustedIp(req);
        if(!ip)return reply(503,{error:'unavailable'});
        return reply(200,await service.start(b,ip));
      }
      if(b.action==='check'&&allowedKeys(b,['action','attempt_id','code'])&&typeof b.attempt_id==='string'&&id.test(b.attempt_id)&&typeof b.code==='string'&&/^\d{6}$/.test(b.code))return reply(200,await service.check(b.attempt_id,b.code));
      if(b.action==='status'&&allowedKeys(b,['action','attempt_id'])&&typeof b.attempt_id==='string'&&id.test(b.attempt_id))return reply(200,await service.status(b.attempt_id));
      return reply(400,{error:'invalid_request'});
    }catch(e){
      if(e?.message==='RATE_LIMIT')return reply(429,{error:'rate_limited'});
      if(e?.message==='INVALID_MOBILE')return reply(400,{error:'invalid_phone'});
      return reply(503,{error:'unavailable'});
    }
  };
}
