// Isolated candidate. Owner SMS is opt-in and uses a server-configured destination.
import {normalizeMobile} from './vonage.mjs';
const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export function createOwnerNotification({rpc,provider,ownerPhone,enabled=false}) {
  const phone=enabled?normalizeMobile(ownerPhone):null;
  return async attempt=>{
    if(!enabled||!uuid.test(attempt??''))return;
    let claim;
    try{claim=await rpc('sms_booking_claim_owner_notice',{p_attempt:attempt});}catch{return;}
    if(!claim||!uuid.test(claim.send_claim??''))return;
    let accepted=false;
    try{
      if(!/^\d{4}-\d{2}-\d{2}$/.test(claim.date??'')||!/^\d{2}:\d{2}$/.test(claim.time??'')
         ||![60,70,90,120,150].includes(claim.minutes)||!Number.isSafeInteger(claim.amount)||claim.amount<0)throw Error('INVALID_NOTICE');
      // Customer identity and private booking URL stay inside the authenticated admin screen.
      const message='MOONone 新規予約確定\n'+claim.date+' '+claim.time+' / '+claim.minutes+'分\n料金：'+claim.amount.toLocaleString('ja-JP')+'円\n詳細は管理画面：\nhttps://piko1551.github.io/MooNone-/admin.html';
      const result=await provider.sendConfirmation(phone,message);
      accepted=result?.accepted===true&&Array.isArray(result.messageIds)&&result.messageIds.length>0;
    }catch{/* delivery may be unknown; do not retry automatically */}
    try{await rpc('sms_booking_finish_owner_notice',{p_attempt:attempt,p_claim:claim.send_claim,p_accepted:accepted});}catch{/* retain processing, no blind resend */}
  };
}
