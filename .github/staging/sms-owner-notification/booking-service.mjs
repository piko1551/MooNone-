// Server-side application core. The eventual HTTP gateway must validate origin,
// request size, client IP provenance, and keep service/provider keys in secrets.
import {normalizeMobile} from './vonage.mjs';
const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const privatePage='https://piko1551.github.io/MooNone-/customer-booking.html';
const ensureId=id=>{if(typeof id!=='string'||!uuid.test(id))throw new Error('INVALID_ATTEMPT');return id;};
export function createBookingService({rpc,provider,notifyOwner=async()=>{}}) {
  async function status(id){
    const s=await rpc('sms_booking_status',{p_attempt:ensureId(id)});
    if(s?.status!=='confirmed')return {status:'not_confirmed'};
    // Public response never exposes phone, provider ID, claim IDs or private token.
    return {status:'confirmed',reservation_id:s.reservation_id,total_amount:s.total_amount,discount_amount:s.discount_amount,requested_coupon_state:s.requested_coupon_state,notification_state:s.notification_state};
  }
  async function notify(id){
    // DB claims atomically; no concurrent or automatic repeat send.
    let claim;
    try {claim=await rpc('sms_booking_claim_notification',{p_attempt:id});} catch {return;}
    if(!claim)return;
    let result;
    try {
      if(!/^[0-9a-f]{64}$/.test(claim.private_token??'')||!Number.isSafeInteger(claim.amount)||claim.amount<0||!uuid.test(claim.send_claim??''))throw new Error('INVALID_NOTIFICATION');
      const text='MOONone ご予約確定\n料金：'+claim.amount.toLocaleString('ja-JP')+'円\n予約確認・変更・キャンセル申請（本人専用）：\n'+privatePage+'#token='+claim.private_token+'\n※URLは他の方に共有しないでください。';
      result=await provider.sendConfirmation(claim.phone,text);
    } catch {result=null;}
    try {
      const accepted=result?.accepted===true&&Array.isArray(result.messageIds)&&result.messageIds.length>0;
      await rpc('sms_booking_finish_notification',{p_attempt:id,p_claim:claim.send_claim,p_accepted:accepted,p_message_ids:accepted?result.messageIds:null});
    } catch { /* State remains processing; never retry blind. */ }
  }
  async function confirmed(id){
    await Promise.all([notify(id),Promise.resolve().then(()=>notifyOwner(id)).catch(()=>{})]);
    return status(id);
  }
  return {
    async start(input,trustedIp){
      if(typeof trustedIp!=='string'||!trustedIp)throw new Error('TRUSTED_IP_REQUIRED');
      const phone='0'+normalizeMobile(input.phone).slice(2);
      const id=ensureId(await rpc('sms_booking_begin',{p_phone:phone,p_ip:trustedIp,p_name:input.name,p_therapist:input.therapist,p_date:input.date,p_time:input.time,p_minutes:input.minutes,p_oil:input.oil,p_coupon:input.coupon??null}));
      const providerId=ensureId(await provider.startVerification(phone));
      await rpc('sms_booking_attach',{p_attempt:id,p_provider:providerId});
      return {status:'code_requested',attempt_id:id};
    },
    async check(id,code){
      ensureId(id);
      if(typeof code!=='string'||!/^\d{6}$/.test(code))throw new Error('INVALID_CODE');
      const before=await status(id);
      if(before.status==='confirmed')return confirmed(id);
      const claim=await rpc('sms_booking_claim',{p_attempt:id});
      const claimId=ensureId(claim.claim_id),providerId=ensureId(claim.provider_request_id);
      let valid=false;
      try {valid=await provider.checkVerification(providerId,code)===true;} catch { /* fail closed */ }
      if(!valid){
        await rpc('sms_booking_reject',{p_attempt:id,p_claim:claimId});
        return {status:'verification_failed'};
      }
      try {await rpc('sms_booking_complete',{p_attempt:id,p_claim:claimId,p_provider:providerId});}
      catch { // Database response may be lost after commit, so reconcile rather than creating another reservation.
        const after=await status(id);
        if(after.status!=='confirmed')return {status:'booking_not_confirmed'};
      }
      return confirmed(id);
    },
    async status(id){return status(id);},
  };
}
