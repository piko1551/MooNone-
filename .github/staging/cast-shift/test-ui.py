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
let actions=[],failDate=null;
const data={name:'テストキャスト',today:'2026-12-22',last_date:'2027-03-22',shifts:[
 {id:'one',work_date:'2026-12-25',start_time:'12:00',end_time:'20:00',can_edit:true},
 {id:'two',work_date:'2026-12-26',start_time:'20:00',end_time:'02:00',can_edit:false}]};
const rpc=async(name,args)=>{actions.push([name,args]);if(name==='cast_shift_summary')return data;if(name==='cast_shift_save'){if(args.p_work_date===failDate)throw Error('重複テスト');if(!args.p_shift_id)data.shifts.push({id:'saved-'+args.p_work_date,work_date:args.p_work_date,start_time:args.p_start_time,end_time:args.p_end_time,can_edit:false});return {id:'saved'};}if(name==='cast_shift_delete')return true;throw Error('unexpected')};
"""
html=(r/'cast-shift.html').read_text()
html=re.sub(r'<meta http-equiv="Content-Security-Policy"[^>]*>','',html)
html=re.sub(r'<script type="module"[^>]*></script>','',html)
html=html.replace('</head>','<style>'+ (r.parents[2]/'customer-booking.css').read_text()+'\n'+(r/'cast-shift.css').read_text()+'</style></head>')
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
    assert page.locator('#month-label').inner_text()=='2026年12月'
    assert page.evaluate('document.documentElement.scrollWidth <= innerWidth')
    assert page.locator('.day[data-date="2026-12-27"]').bounding_box()['height'] >= 44
    assert page.locator('[data-date="2026-12-21"]').is_disabled()
    for day in ['2026-12-27','2026-12-29','2026-12-30']:
        page.locator(f'.day[data-date="{day}"]').click()
    page.locator('#all-start').select_option('14:00')
    page.locator('#all-end').select_option('22:00')
    page.locator('#apply-times').click()
    page.locator('select[data-date="2026-12-29"][data-field="end"]').select_option('02:00')
    page.locator('#next-month').click()
    page.locator('.day[data-date="2027-01-02"]').click()
    assert '4日選択中' in page.locator('#selection-count').inner_text()
    page.evaluate("failDate='2026-12-30'")
    page.locator('#batch-save').click()
    assert '2 / 4日分' in page.locator('#notice').inner_text()
    assert '2日選択中' in page.locator('#selection-count').inner_text()
    assert page.evaluate("actions.filter(a=>a[0]==='cast_shift_save').map(a=>a[1].p_work_date)")==['2026-12-27','2026-12-29','2026-12-30']
    assert page.evaluate("actions.filter(a=>a[0]==='cast_shift_save')[1][1].p_end_time")=='02:00'
    page.evaluate("failDate=null")
    page.locator('#batch-save').click()
    assert '2日分のシフトを提出・公開しました' in page.locator('#notice').inner_text()
    assert '0日選択中' in page.locator('#selection-count').inner_text()
    assert page.evaluate("actions.filter(a=>a[0]==='cast_shift_save').map(a=>a[1].p_work_date)")==['2026-12-27','2026-12-29','2026-12-30','2026-12-30','2027-01-02']
    page.locator('#next-month').click()
    for day in range(1,10):
        page.locator(f'.day[data-date="2027-02-{day:02d}"]').click()
    assert '9日選択中' in page.locator('#selection-count').inner_text()
    page.locator('#clear-days').click()
    assert page.locator('#batch-save').is_disabled()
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
