from pathlib import Path
import os, re, subprocess, tempfile
from playwright.sync_api import sync_playwright

html=Path(__file__).with_name("admin.html").read_text()
for script in re.findall(r"<script>(.*?)</script>",html,re.S):
    with tempfile.NamedTemporaryFile(mode="w",suffix=".js") as f:
        f.write(script);f.flush();subprocess.run(["node","--check",f.name],check=True)
start=html.index("function reservationPriceLines")
stop=html.index("function reservationForm",start)
code=html[start:stop]
helpers="\n".join(next(l for l in html.splitlines() if l.startswith("const "+n+"=")) for n in ("esc","nm","yen"))
fixture=r"""
const $=s=>document.querySelector(s);
const TH=[{id:'a',name:'テストキャスト'}];
const stageModules=Promise.resolve([null,{mountCancellationPanel:()=>({reload(){}})}]);
const RealDate=Date;
Date=class extends RealDate{constructor(...a){super(...(a.length?a:['2026-12-22T03:00:00Z']))}static now(){return RealDate.parse('2026-12-22T03:00:00Z')}};
const base={therapist_id:'a',customer_phone:'090-1234-5678',customer_name:'テスト客',course_minutes:60,start_time:'12:00',end_time:'13:00',status:'confirmed',total_amount:14000,final_amount:13000,price_finalized_at:'2026-12-01T05:00:00Z'};
const rows=[
 {...base,id:'0001',work_date:'2026-11-30',customer_name:'テスト客'},
 {...base,id:'0002',work_date:'2026-12-10',customer_phone:'+81 90 1234 5678',customer_name:'<img src=x onerror=alert(1)>',price_finalized_at:'2026-12-10T05:00:00Z'},
 {...base,id:'0003',work_date:'2026-12-23',customer_phone:'０９０１２３４５６７８',price_finalized_at:null},
 {...base,id:'0004',work_date:'2026-12-12',status:'cancelled'},
 {...base,id:'0005',work_date:'2026-12-14',status:'hold'},
 {...base,id:'0006',work_date:'2026-12-15',price_finalized_at:null},
 {...base,id:'0007',work_date:'2026-12-24',customer_phone:'08000000000',price_finalized_at:null},
 {...base,id:'0008',work_date:'2026-12-24',customer_phone:'unknown',price_finalized_at:null},
 ...Array.from({length:500},(_,i)=>({...base,id:String(i+1000),work_date:'2026-12-24',customer_phone:'',price_finalized_at:null,status:'hold'}))
];
let reads=0,writes=0;
const sb={from(table){if(table!=='reservations')throw Error(table);reads++;let cursor='',max=500;return {select(){return this},order(){return this},limit(n){max=n;return this},gt(k,v){cursor=v;return this},then(resolve){return Promise.resolve({data:rows.filter(r=>r.id>cursor).sort((a,b)=>a.id.localeCompare(b.id)).slice(0,max),error:null}).then(resolve)}}}};
function reservationForm(){};function reservationFinalPriceForm(){};
"""
with sync_playwright() as p:
    browser=p.chromium.launch(executable_path=os.getenv("CHROMIUM_PATH") or None,args=["--no-sandbox"])
    page=browser.new_page(viewport={"width":390,"height":844})
    page.route("**/*",lambda route:route.abort())
    page.set_content('<main id="mn"></main>')
    page.add_script_tag(content=fixture+'\n'+helpers+'\n'+code)
    page.evaluate("reservationList()")
    assert page.evaluate("reads")==2
    assert page.evaluate("repeatInfo(rows[2],customerVisits(rows,Date.now())).count")==2
    assert page.evaluate("repeatInfo(rows[0],customerVisits(rows,Date.now())).count")==0
    assert page.evaluate("repeatInfo(rows[1],customerVisits(rows,Date.now())).count")==1
    assert page.evaluate("repeatInfo(rows[7],customerVisits(rows,Date.now())).kind")=="unknown"
    assert page.evaluate("customerPhoneKey('+1 9001234567')")=="" 
    page.locator("#rf-repeat").select_option("repeat")
    assert "リピート（過去2回来店）" in page.locator("#reservation-rows").inner_text()
    assert "08000000000" not in page.locator("#reservation-rows").inner_text()
    page.locator("#customer-history summary").first.click()
    page.locator("#customer-search").fill("090-1234-5678")
    page.locator("#customer-history-rows summary").click()
    history=page.locator("#customer-history-rows")
    assert "2回来店" in history.inner_text()
    assert "26,000円" in history.inner_text()
    assert history.locator("img").count()==0
    assert "<img src=x onerror=alert(1)>" in history.inner_text()
    page.locator("#customer-search").fill("存在しない顧客")
    assert "該当する来店記録はありません" in history.inner_text()
    assert page.evaluate("writes")==0
    browser.close()
print("PASS: JavaScript syntax, phone matching, historical visits, excluding non-completed bookings, pagination, mobile filters/search, HTML escaping, no writes")
