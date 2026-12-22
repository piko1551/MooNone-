from pathlib import Path
import re, subprocess, tempfile
from playwright.sync_api import sync_playwright
r=Path(__file__).parent
s=(r/'admin.html').read_text()
for code in re.findall(r'<script>(.*?)</script>',s,re.S):
    with tempfile.NamedTemporaryFile(suffix='.js',mode='w') as f:
        f.write(code);f.flush();subprocess.run(['node','--check',f.name],check=True)
assert 'name="extension_minutes" type="number" value="${Number(r.extension_minutes||0)}" readonly' in s
assert 'name="extension_fee" type="number" value="${Number(r.extension_fee||0)}" readonly' in s
assert '${extensionSection(r)}' in s and 'bindReservationExtension(r);' in s
code=s[s.index('function extensionEndAt'):s.index('function reservationForm')]
fixture=r"""
const $=x=>document.querySelector(x),esc=x=>String(x).replace(/[&<>"']/g,'');
const yen=x=>'¥'+Number(x).toLocaleString('ja-JP');
const reservationTimeLabel=r=>r.start_time+'〜'+r.end_time;
const reservationEndAt=r=>Date.parse(r.work_date+'T'+r.end_time+'+09:00')+Number(r.end_day_offset||0)*86400000;
const today=new Date(Date.now()+86400000).toISOString().slice(0,10);
const r={id:'test',therapist_id:'cast',work_date:today,start_time:'22:45',end_time:'23:45',end_day_offset:0,course_minutes:60,status:'confirmed',extension_minutes:0,extension_fee:0};
let calls=[],saved=null,conflict=true;
window.confirm=()=>true;window.alert=()=>{};
const sb={rpc:async(name,args)=>{calls.push([name,args]);return conflict?{error:{message:'次の予約に重なります'}}:{data:{...r,end_time:'00:15',end_day_offset:1,extension_minutes:30,extension_fee:6000}}}};
function reservationForm(r){saved=r;}
"""
with sync_playwright() as p:
    browser=p.chromium.launch(args=['--no-sandbox'])
    page=browser.new_page(viewport={'width':390,'height':844})
    page.set_content('<main id="root"></main>')
    page.add_script_tag(content=fixture+'\n'+code)
    page.evaluate("document.querySelector('#root').innerHTML=extensionSection(r);bindReservationExtension(r)")
    page.locator('#extension-add').select_option('30')
    assert '¥6,000' in page.locator('#extension-preview').inner_text()
    page.locator('#extension-save').click()
    assert '次の予約' in page.locator('#extension-message').inner_text()
    assert page.locator('#extension-save').is_enabled()
    page.evaluate('conflict=false')
    page.locator('#extension-save').click()
    assert page.evaluate("saved.extension_fee===6000&&saved.end_day_offset===1")
    assert page.evaluate("calls.at(-1)[0]")== 'admin_extend_reservation'
    args=page.evaluate("calls.at(-1)[1]")
    assert args['p_expected_minutes']==0 and args['p_add_minutes']==30 and args['p_expected_therapist_id']=='cast' and args['p_expected_end_at'].endswith('T23:45:00')
    assert page.evaluate("extensionSection({...r,price_finalized_at:'now'})")== ''
    browser.close()
print('Mobile extension UI and final price field checks passed')
