import test from 'node:test';
import assert from 'node:assert/strict';
import {createOwnerNotification} from './owner-notification.mjs';
const attempt='10000000-0000-4000-8000-000000000001',claim='10000000-0000-4000-8000-000000000002';
function fixture({enabled=true,confirmed=true,sendFails=false,finishFails=false}={}){
  let state='pending';const sent=[],calls=[];
  const rpc=async (name,args)=>{
    calls.push(name);
    assert.equal(args.p_attempt,attempt);
    if(name==='sms_booking_claim_owner_notice'){
      if(!confirmed||state!=='pending')return null;
      state='processing';
      return {send_claim:claim,date:'2099-01-01',time:'15:00',minutes:60,amount:14000};
    }
    assert.equal(name,'sms_booking_finish_owner_notice');assert.equal(args.p_claim,claim);
    if(finishFails)throw Error('response lost');
    state=args.p_accepted?'accepted':'unknown';
  };
  const provider={async sendConfirmation(phone,message){sent.push({phone,message});if(sendFails)throw Error('unknown');return {accepted:true,messageIds:['test']};}};
  return {notice:createOwnerNotification({rpc,provider,ownerPhone:'09000000000',enabled}),sent,calls,state:()=>state};
}
test('disabled owner notice never invokes RPC or provider',async()=>{const f=fixture({enabled:false});await f.notice(attempt);assert.deepEqual(f.calls,[]);assert.deepEqual(f.sent,[]);});
test('unconfirmed booking never alerts owner',async()=>{const f=fixture({confirmed:false});await f.notice(attempt);assert.equal(f.sent.length,0);});
test('confirmed booking alerts configured owner exactly once even concurrently',async()=>{const f=fixture();await Promise.all([f.notice(attempt),f.notice(attempt)]);assert.equal(f.sent.length,1);assert.equal(f.sent[0].phone,'819000000000');assert.match(f.sent[0].message,/15:00.*60分/);assert.match(f.sent[0].message,/14,000円/);assert.match(f.sent[0].message,/admin\.html/);assert.doesNotMatch(f.sent[0].message,/token=|09000000000/);assert.equal(f.state(),'accepted');});
test('ambiguous provider or DB failure never resends',async()=>{for(const options of [{sendFails:true},{finishFails:true}]){const f=fixture(options);await f.notice(attempt);await f.notice(attempt);assert.equal(f.sent.length,1);assert.equal(f.state(),options.sendFails?'unknown':'processing');}});
