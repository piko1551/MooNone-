from pathlib import Path
import re, subprocess, tempfile, base64
from playwright.sync_api import sync_playwright
r=Path(__file__).parent
root=r.parents[2]
for name in ['cast-shift.mjs','cast-portal.mjs']:
    subprocess.run(['node','--check',str(r/name)],check=True)
for code in re.findall(r'<script>(.*?)</script>',(r/'index.html').read_text(),re.S):
    with tempfile.NamedTemporaryFile(suffix='.js',mode='w') as f:
        f.write(code);f.flush();subprocess.run(['node','--check',f.name],check=True)
html=(r/'cast-shift.html').read_text()
html=re.sub(r'<meta http-equiv="Content-Security-Policy"[^>]*>','',html)
html=re.sub(r'<script type="module"[^>]*></script>','',html)
html=html.replace('</head>','<style>'+ (root/'customer-booking.css').read_text()+'\n'+(r/'cast-shift.css').read_text()+'</style></head>')
raw=(r/'cast-shift.mjs').read_text()
shift=raw[raw.index('export function parseToken'):raw.index("if(typeof document!==")].replace('export function ','function ')
raw=(r/'cast-portal.mjs').read_text()
portal=raw[raw.index('export async function compressPhoto'):raw.index("if(typeof document!==")].replace('export async function ','async function ').replace('export function ','function ')
fixture=r"""
const API_ORIGIN='https://fixture.invalid',PUBLIC_KEY='synthetic';
let actions=[],diaries=[];
const shifts={name:'テストキャスト',today:'2026-12-22',last_date:'2027-03-22',shifts:[]};
const rpc=async(name,args={})=>{
 actions.push([name,args]);
 if(name==='cast_shift_summary')return shifts;
 if(name==='cast_shift_save')return {id:'saved'};
 if(name==='cast_portal_rewards')return {today_total:10000,month_total:30000,total:40000,paid:30000,unpaid:10000,records:[{service_date:'2026-12-22',amount:10000,status:'unpaid'}]};
 if(name==='cast_portal_diary_list')return diaries.slice(args.p_offset,args.p_offset+21);
 if(name==='cast_portal_diary_save'){const id=args.p_id||'post1';diaries=diaries.filter(x=>x.id!==id);diaries.push({id,posted_at:'2026-12-22T05:00:00Z',title:args.p_title,body:args.p_body,has_photo:true});return {id};}
 if(name==='cast_portal_diary_hide'){diaries=diaries.filter(x=>x.id!==args.p_id);return true;}
 throw Error('unexpected request');
};
"""
with sync_playwright() as p:
    browser=p.chromium.launch(args=['--no-sandbox'])
    page=browser.new_page(viewport={'width':390,'height':844})
    page.route('**/*',lambda route:route.abort())
    page.set_content(html)
    page.add_script_tag(content=fixture+'\n'+shift+'\n'+portal)
    page.evaluate("mountShiftPage(document,rpc,()=>true)")
    page.evaluate("mountPortal(document,rpc,()=>true)")
    assert page.get_by_role('button',name='シフト',exact=True).is_visible()
    assert page.locator('.day[data-date="2026-12-23"]').is_visible()
    page.locator('.day[data-date="2026-12-23"]').click()
    assert '1日選択中' in page.locator('#selection-count').inner_text()
    page.get_by_role('button',name='報酬',exact=True).click()
    assert '¥30,000' in page.locator('#reward-totals').inner_text()
    assert '未払い' in page.locator('#reward-list').inner_text()
    page.get_by_role('button',name='写メ日記',exact=True).click()
    assert page.locator('#reward-totals').inner_text()==''
    photo=base64.b64decode(page.evaluate("(()=>{let c=document.createElement('canvas');c.width=100;c.height=100;let x=c.getContext('2d');x.fillStyle='pink';x.fillRect(0,0,100,100);return c.toDataURL('image/png').split(',')[1]})()"))
    page.locator('#diary-photo').set_input_files({'name':'photo.png','mimeType':'image/png','buffer':photo})
    page.locator('#diary-preview').wait_for(state='visible')
    assert page.locator('#diary-preview').get_attribute('src').startswith('data:image/jpeg;base64,')
    page.locator('#diary-title').fill('新しい日記')
    page.locator('#diary-body').fill('<script>テスト</script>')
    page.locator('#diary-save').click()
    assert '日記を公開しました' in page.locator('#diary-status').inner_text()
    assert '<script>テスト</script>' in page.locator('#diary-list').inner_text()
    assert page.locator('#diary-list script').count()==0
    assert page.evaluate("actions.find(a=>a[0]==='cast_portal_diary_save')[1].p_photo.startsWith('data:image/jpeg;base64,')")
    page.locator('#diary-list').get_by_role('button',name='編集',exact=True).click()
    page.locator('#diary-title').fill('編集済み')
    page.locator('#diary-save').click()
    assert page.evaluate("actions.filter(a=>a[0]==='cast_portal_diary_save').at(-1)[1].p_photo") is None
    page.get_by_role('button',name='公開を取り消す',exact=True).click()
    assert '公開中の日記はありません' in page.locator('#diary-list').inner_text()
    page.get_by_role('button',name='シフト',exact=True).click()
    assert '1日選択中' in page.locator('#selection-count').inner_text()
    assert page.evaluate('document.documentElement.scrollWidth <= innerWidth')
    browser.close()
print('Synthetic mobile cast portal shift, reward, photo and diary UI passed')
