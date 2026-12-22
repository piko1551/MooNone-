from pathlib import Path
import re, subprocess,tempfile
r=Path(__file__).parent
subprocess.run(['node','--check',str(r/'cast-shift.mjs')],check=True)
for code in re.findall(r'<script>(.*?)</script>',(r/'admin.html').read_text(),re.S):
    with tempfile.NamedTemporaryFile(suffix='.js',mode='w') as f:
        f.write(code);f.flush();subprocess.run(['node','--check',f.name],check=True)
print('Candidate frontend syntax verified')

from playwright.sync_api import sync_playwright
raw=(r/'cast-shift.mjs').read_text()
code=raw[raw.index('export function parseToken'):raw.index("if(typeof document!==")]
code=code.replace('export function ','function ')
fixture=r"""
const API_ORIGIN='https://fixture.invalid',PUBLIC_KEY='synthetic';
let actions=[];
const data={name:'テストキャスト',today:'2026-12-22',last_date:'2027-03-22',shifts:[
 {id:'one',work_date:'2026-12-25',start_time:'12:00',end_time:'20:00',can_edit:true},
 {id:'two',work_date:'2026-12-26',start_time:'20:00',end_time:'02:00',can_edit:false}]};
const rpc=async(name,args)=>{actions.push([name,args]);if(name==='cast_shift_summary')return data;if(name==='cast_shift_save')return {id:'saved'};if(name==='cast_shift_delete')return true;throw Error('unexpected')};
"""
html=(r/'cast-shift.html').read_text()
html=re.sub(r'<meta http-equiv="Content-Security-Policy"[^>]*>','',html)
html=re.sub(r'<script type="module"[^>]*></script>','',html)
with sync_playwright() as p:
    browser=p.chromium.launch(args=['--no-sandbox'])
    page=browser.new_page(viewport={'width':390,'height':844})
    page.route('**/*',lambda route:route.abort())
    page.set_content(html)
    page.add_script_tag(content=fixture+'\n'+code)
    page.evaluate("mountShiftPage(document,rpc,()=>true)")
    assert 'テストキャスト' in page.locator('#cast-name').inner_text()
    assert '翌02:00' in page.locator('#shifts').inner_text()
    assert page.get_by_role('button',name='編集',exact=True).count()==1
    assert page.get_by_role('button',name='削除',exact=True).count()==1
    page.locator('#date').fill('2026-12-27')
    page.locator('#start').select_option('14:00')
    page.locator('#end').select_option('22:00')
    page.get_by_role('button',name='シフトを提出する').click()
    assert '公開しました' in page.locator('#notice').inner_text()
    assert page.evaluate("actions.find(a=>a[0]==='cast_shift_save')[1]")=={'p_shift_id':None,'p_work_date':'2026-12-27','p_start_time':'14:00','p_end_time':'22:00'}
    page.get_by_role('button',name='編集',exact=True).click()
    page.locator('#end').select_option('21:00')
    page.get_by_role('button',name='変更を保存する').click()
    assert page.evaluate("actions.filter(a=>a[0]==='cast_shift_save').at(-1)[1].p_shift_id")=='one'
    page.get_by_role('button',name='削除',exact=True).click()
    assert page.evaluate("actions.find(a=>a[0]==='cast_shift_delete')[1].p_shift_id")=='one'
    assert page.evaluate("parseToken('#token='+'a'.repeat(64))")=='a'*64
    assert page.evaluate("parseToken('#token=invalid')") is None
    browser.close()
print('Synthetic mobile shift submission/edit/delete UI passed')
