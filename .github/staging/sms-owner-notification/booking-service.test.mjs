import test from 'node:test';
import assert from 'node:assert/strict';
import {createBookingService} from './booking-service.mjs';
const id='10000000-0000-4000-8000-000000000001',providerId='10000000-0000-4000-8000-000000000002',claimId='10000000-0000-4000-8000-000000000003',sendId='10000000-0000-4000-8000-000000000004';
const validInput={phone:'09000000000',name:'Synthetic',therapist:'test',date:'2099-01-01',time:'13:00',minutes:60,oil:'ノーマルオイル',coupon:null};
function fixture({correct=true,sendError=false,conflict=false,lostCommit=false,finishError=false,notifyOwner}={}){
  let booking=false,outbox='pending',waiting=false,checking=false;
  const calls=[],sent=[];
  const rpc=async (name,args)=>{
    calls.push(name);
    switch(name){
      case 'sms_booking_begin': assert.equal(args.p_ip,'203.0.113.10'); assert.equal(args.p_phone,'09000000000');return id;
      case 'sms_booking_attach': assert.equal(args.p_provider,providerId);waiting=true;return null;
      case 'sms_booking_status':return booking?{status:'confirmed',reservation_id:'synthetic',total_amount:18000,discount_amount:1000,requested_coupon_state:'approved',notification_state:outbox}:{status:'not_confirmed'};
      case 'sms_booking_claim':if(!waiting||checking)throw Error('not waiting');checking=true;return {claim_id:claimId,provider_request_id:providerId};
      case 'sms_booking_reject':assert.equal(args.p_claim,claimId);checking=false;return null;
      case 'sms_booking_complete':assert.equal(args.p_provider,providerId);assert.equal(args.p_claim,claimId);if(conflict)throw Error('conflict');booking=true;waiting=false;if(lostCommit)throw Error('lost');return {status:'confirmed'};
      case 'sms_booking_claim_notification':if(!booking||outbox!=='pending')return null;outbox='processing';return {send_claim:sendId,phone:'09000000000',amount:17000,private_token:'a'.repeat(64)};
      case 'sms_booking_finish_notification':assert.equal(args.p_claim,sendId);if(finishError)throw Error('lost');outbox=args.p_accepted?'accepted':'unknown';return null;
      default:throw Error('unexpected RPC');
    }
  };
  const provider={async startVerification(phone){calls.push('provider_start');assert.equal(phone,'09000000000');return providerId;},async checkVerification(p,code){calls.push('provider_check');assert.equal(p,providerId);return correct;},async sendConfirmation(phone,text){calls.push('provider_send');sent.push({phone,text});if(sendError)throw Error('network outcome unknown');return {accepted:true,messageIds:['synthetic']};}};
  return {api:createBookingService({rpc,provider,notifyOwner}),calls,sent};
}
async function start(f){const r=await f.api.start(validInput,'203.0.113.10');assert.deepEqual(r,{status:'code_requested',attempt_id:id});}
test('start binds provider only after DB allowance; no exposed provider request',async()=>{const f=fixture();await start(f);assert.deepEqual(f.calls,['sms_booking_begin','provider_start','sms_booking_attach']);});
test('verified booking sends one private link with final discounted price',async()=>{const f=fixture();await start(f);const r=await f.api.check(id,'123456');assert.equal(r.status,'confirmed');assert.equal(r.notification_state,'accepted');assert.equal(f.sent.length,1);assert.match(f.sent[0].text,/17,000円/);assert.match(f.sent[0].text,/customer-booking\.html#token=a{64}\n/);const demo=f.sent[0].text+'[FREE SMS DEMO, TEST MESSAGE]';const isolated=demo.split('\n').find(line=>line.startsWith('https://'));assert.equal(new URL(isolated).hash,'#token='+'a'.repeat(64));assert.ok(!JSON.stringify(r).includes('a'.repeat(64)));await f.api.check(id,'123456');assert.equal(f.sent.length,1);assert.equal(f.calls.filter(v=>v==='sms_booking_complete').length,1);});
test('incorrect code cannot book or send',async()=>{const f=fixture({correct:false});await start(f);assert.deepEqual(await f.api.check(id,'123456'),{status:'verification_failed'});assert.equal(f.sent.length,0);assert.ok(!f.calls.includes('sms_booking_complete'));});
test('slot conflict never sends confirmation',async()=>{const f=fixture({conflict:true});await start(f);assert.deepEqual(await f.api.check(id,'123456'),{status:'booking_not_confirmed'});assert.equal(f.sent.length,0);});
test('lost database reply reconciles without second booking',async()=>{const f=fixture({lostCommit:true});await start(f);assert.equal((await f.api.check(id,'123456')).status,'confirmed');assert.equal(f.sent.length,1);});
test('ambiguous SMS failure or lost finish response never repeats send',async()=>{for(const options of [{sendError:true},{finishError:true}]){const f=fixture(options);await start(f);const r=await f.api.check(id,'123456');assert.equal(r.status,'confirmed');assert.equal(r.notification_state,options.sendError?'unknown':'processing');await f.api.check(id,'123456');assert.equal(f.sent.length,1);}});
test('malformed token/code/IP fail before calling provider',async()=>{const f=fixture();await assert.rejects(f.api.start(validInput,''),/TRUSTED_IP_REQUIRED/);await assert.rejects(f.api.check('bad','123456'),/INVALID_ATTEMPT/);await assert.rejects(f.api.check(id,'abcdef'),/INVALID_CODE/);assert.equal(f.calls.length,0);});

test('owner notification hook only runs after confirmed booking and failure does not undo booking',async()=>{
  let ownerCalls=0;const notifyOwner=async attempt=>{assert.equal(attempt,id);ownerCalls++;throw Error('notice failed');};
  for(const options of [{correct:false},{conflict:true}]){const f=fixture({...options,notifyOwner});await start(f);await f.api.check(id,'123456');}
  assert.equal(ownerCalls,0);const f=fixture({notifyOwner,lostCommit:true});await start(f);const result=await f.api.check(id,'123456');
  assert.equal(result.status,'confirmed');assert.equal(result.notification_state,'accepted');assert.equal(ownerCalls,1);
});
