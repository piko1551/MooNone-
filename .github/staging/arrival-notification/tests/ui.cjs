const {chromium}=require('playwright');
const fs=require('node:fs/promises');
const path=require('node:path');
const assert=require('node:assert/strict');
const site=path.resolve(__dirname,'../../../..');
(async()=>{
 const browser=await chromium.launch({...(process.env.CHROMIUM_PATH?{executablePath:process.env.CHROMIUM_PATH}:{}),headless:true,args:['--no-sandbox']});
 try{
 const ctx=await browser.newContext({viewport:{width:390,height:844},deviceScaleFactor:2,isMobile:true,hasTouch:true,serviceWorkers:'block'});
 let arrived=false,ack=false,posted=0,otherAccess=0,networkEscape=0; const errors=[];
 const fakeToken=ch=>ch.repeat(64);
 const bookingSummary={status:'confirmed',cancellation_state:'none',therapist_name:'テストA',work_date:'2026-12-28',start_time:'14:00',end_time:'15:00',start_day_offset:0,end_day_offset:0,course_minutes:60,oil_type:'ノーマル',total_amount:18000,discount_amount:0,can_change:true,can_request_cancel:true};
 const row={reservation_id:'test-r1',customer_name:'架空客A',work_date:'2026-12-28',start_time:'14:00',end_time:'15:00',start_day_offset:0,end_day_offset:0,course_minutes:60,cancellation_state:'none'};
 const status=()=>({state:ack?'acknowledged':arrived?'arrived':'available',can_arrive:!arrived});
 await ctx.route('**/*',async route=>{
  const u=new URL(route.request().url());
  if(u.hostname==='piko1551.github.io'&&u.pathname.startsWith('/MooNone-/')){
    const f=u.pathname.split('/').pop();
    if(f==='admin-test.html')return route.fulfill({contentType:'text/html; charset=utf-8',body:'<!doctype html><meta charset="utf-8"><section id="admin"></section><script type="module">import {mountAdminArrivals} from "./admin-arrival.mjs";mountAdminArrivals(document.getElementById("admin"),async()=>({data:[{therapist_name:"テストA",customer_name:"架空客A",work_date:"2026-12-28",start_time:"14:00",acknowledged_at:"2026-12-28T05:00:00Z"}]}));</script>'});
    try{return route.fulfill({contentType:f.endsWith('.mjs')?'text/javascript; charset=utf-8':f.endsWith('.css')?'text/css; charset=utf-8':'text/html; charset=utf-8',body:await fs.readFile(path.join(site,f))});}catch{return route.fulfill({status:404,body:'Not found'});}
  }
  if(u.hostname.endsWith('.supabase.co')&&u.pathname.includes('/rest/v1/rpc/')){
    const name=u.pathname.split('/').pop(),args=route.request().postDataJSON(),token=args.p_token;
    const ok=data=>route.fulfill({contentType:'application/json',body:JSON.stringify(data)});
    if(token===fakeToken('1')){
      if(name==='customer_booking_summary')return ok(bookingSummary);
      if(name==='customer_arrival_status')return ok(status());
      if(name==='customer_report_arrival'){posted++;arrived=true;return ok(status());}
    }
    if(token===fakeToken('a')||token===fakeToken('b')){
      const isA=token===fakeToken('a');
      if(name==='cast_shift_summary')return ok({name:isA?'テストA':'テストB',today:'2026-12-28',last_date:'2027-03-28',shifts:[]});
      if(name==='cast_arrival_bookings'){
        if(!isA)otherAccess++;
        return ok(isA?[{...row,arrival_id:arrived?'00000000-0000-4000-8000-000000000001':null,arrived_at:arrived?'2026-12-28T05:00:00Z':null,acknowledged_at:ack?'2026-12-28T05:01:00Z':null}]:[{...row,reservation_id:'test-r2',customer_name:'架空客B',arrival_id:null,arrived_at:null,acknowledged_at:null}]);
      }
      if(name==='cast_acknowledge_arrival'&&isA){ack=true;return ok({state:'acknowledged'});}
    }
    return route.fulfill({status:400,contentType:'application/json',body:'{"message":"Unexpected request"}'});
  }
  networkEscape++;return route.abort();
 });
 const open=async(filename,token)=>{const p=await ctx.newPage();p.on('pageerror',e=>errors.push(e.message));p.on('dialog',d=>d.accept());await p.goto('https://piko1551.github.io/MooNone-/'+filename+(token?'#token='+token:''));return p;};
 const customer=await open('customer-booking.html',fakeToken('1'));
 await customer.getByRole('button',{name:'指定場所に到着しました'}).waitFor({state:'visible'});
 assert(await customer.locator('#booking').innerText().then(x=>x.includes('テストA')));
 assert(await customer.getByRole('button',{name:'キャンセルを申請する'}).isVisible());
 const a=await open('cast-shift.html',fakeToken('a')),b=await open('cast-shift.html',fakeToken('b'));
 await a.locator('#arrival-tab').click();await b.locator('#arrival-tab').click();
 await a.getByText('架空客A ／ 60分').waitFor();await b.getByText('架空客B ／ 60分').waitFor();
 assert(!(await b.locator('#arrival-list').innerText()).includes('架空客A'));
 await customer.getByRole('button',{name:'指定場所に到着しました'}).click();
 await customer.getByText('到着連絡を担当キャストに送りました。確認をお待ちください。').waitFor();
 // Server-driven polling (10s) or manual refresh should surface the same arrival.
 await a.locator('#arrival-list-refresh').click();
 await a.getByText('お客様が到着しました').waitFor();
 assert(await a.locator('#arrival-banner').isVisible());
 await b.locator('#arrival-list-refresh').click();
 assert(!(await b.locator('#arrival-list').innerText()).includes('架空客A'));
 assert(!(await b.locator('#arrival-banner').isVisible()));
 await a.getByRole('button',{name:'到着を確認する'}).click();
 await a.getByText('到着確認済み').waitFor();
 await customer.locator('#arrival-refresh').click();
 await customer.getByText('担当キャストが到着を確認しました。').waitFor();
 assert.equal(posted,1);assert(otherAccess>0);
 const admin=await open('admin-test.html');try{await admin.getByText(/テストA ／ 架空客A.*キャスト確認済み/).waitFor({timeout:10000});}catch(err){console.error('Admin fixture:',await admin.locator('body').innerText(),'page errors:',errors);throw err;}
 for(const p of [customer,a,b,admin])assert(await p.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),'mobile page overflows');
 assert.deepEqual(errors,[]);assert.equal(networkEscape,0);
 console.log('PASS: iPhone-size browser, customer arrival, existing cancellation UI, assigned cast only, acknowledgement, manager UI adapter, no external requests');
 }finally{await browser.close();}
})().catch(e=>{console.error(e);process.exit(1)});
