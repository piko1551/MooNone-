import test from 'node:test';
import assert from 'node:assert/strict';
import {createVonage,normalizeMobile} from './vonage.mjs';

const id='12345678-1234-1234-1234-123456789abc';
const mobile='09000000000'; // Synthetic value; never passed to the internet.
const make=(response)=>{
  const calls=[];
  const api=createVonage({apiKey:'fake-key',apiSecret:'fake-secret',fetchImpl:async (url,opts)=>{
    calls.push({url,opts});
    if (response instanceof Error) throw response;
    return new Response(JSON.stringify(response.body),{status:response.status});
  }});
  return {api,calls};
};
test('only canonical Japanese mobile numbers accepted',()=>{
  for(const n of [mobile,'０９０－００００－００００','+81 90 0000 0000','819000000000']) assert.equal(normalizeMobile(n),'819000000000');
  for(const n of ['+1 09000000000','0312345678','+8109000000000','090x00000000','+09000000000','']) assert.throws(()=>normalizeMobile(n),/INVALID_MOBILE/);
});
test('one SMS-only Verify request, no voice fallback',async()=>{
  const {api,calls}=make({status:202,body:{request_id:id}});
  assert.equal(await api.startVerification(mobile),id);
  assert.equal(calls.length,1);
  assert.equal(calls[0].url,'https://api.nexmo.com/v2/verify/');
  const b=JSON.parse(calls[0].opts.body);
  assert.deepEqual(b.workflow,[{channel:'sms',to:'819000000000'}]);
  assert.equal(b.code_length,6);assert.equal(b.fraud_check,true);
  assert.equal(calls[0].opts.redirect,'error');
});
test('only exact request ID and completed status validate',async()=>{
  const {api,calls}=make({status:200,body:{request_id:id,status:'completed'}});
  assert.equal(await api.checkVerification(id,'012345'),true);
  assert.deepEqual(JSON.parse(calls[0].opts.body),{code:'012345'});
  for(const body of [{request_id:id,status:'pending'},{request_id:'another',status:'completed'},{}]){
    await assert.rejects(make({status:200,body}).api.checkVerification(id,'012345'),/VERIFICATION_NOT_COMPLETED/);
  }
  await assert.rejects(api.checkVerification('../other','123456'),/INVALID_CODE_REQUEST/);
  await assert.rejects(api.checkVerification(id,'1234'),/INVALID_CODE_REQUEST/);
  assert.equal(calls.length,1);
});
test('wrong code/provider errors fail closed; network failure does not retry',async()=>{
  await assert.rejects(make({status:400,body:{detail:'sensitive'}}).api.checkVerification(id,'123456'),/^Error: SMS_PROVIDER_REJECTED$/);
  const {api,calls}=make(new Error('sensitive'));
  await assert.rejects(api.startVerification(mobile),/^Error: SMS_PROVIDER_OUTCOME_UNKNOWN$/);
  assert.equal(calls.length,1);
});
test('confirmation is Unicode and accepted status is not delivery',async()=>{
  const {api,calls}=make({status:200,body:{messages:[{status:'0','message-id':'synthetic'}]}});
  assert.deepEqual(await api.sendConfirmation(mobile,'ご予約確定'),{accepted:true,messageIds:['synthetic']});
  assert.equal(calls[0].opts.body.get('type'),'unicode');
  assert.equal(calls[0].opts.body.get('to'),'819000000000');
  await assert.rejects(make({status:200,body:{messages:[{status:'0','message-id':'synthetic'},{status:'1'}]}}).api.sendConfirmation(mobile,'ご予約確定'),/SMS_NOT_ACCEPTED/);
});
