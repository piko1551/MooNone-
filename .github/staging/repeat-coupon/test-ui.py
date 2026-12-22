from pathlib import Path
import re, subprocess, tempfile

root=Path(__file__).parent
admin=(root/'admin.html').read_text()
reserve=(root/'reserve.js').read_text()
subprocess.run(['node','--check',str(root/'reserve.js')],check=True)
for code in re.findall(r'<script>(.*?)</script>',admin,re.S):
    with tempfile.NamedTemporaryFile(suffix='.js',mode='w') as f:
        f.write(code);f.flush();subprocess.run(['node','--check',f.name],check=True)
# Exercise the exact admin rendering and public coupon list code using synthetic inputs.
admin_code=admin[admin.index('function reservationPriceLines'):admin.index('function reservationTimeLabel')]
inp_code=admin[admin.index('const inp='):admin.index('async function up(')]
coupon_code=reserve[reserve.index('function selectedCoupon()'):reserve.index("get('rpc/booking_coupons_v2')")]
fixture=r'''
const assert=require('node:assert/strict');
const yen=n=>n+'円';
const esc=t=>String(t??'').replace(/[&<>]/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;'}[c]));
const r={requested_coupon_id:'repeat',requested_coupon_title:'リピート割引',requested_coupon_amount:1000,requested_coupon_state:'pending',total_amount:14000};
const couponSel={value:'',options:[],set innerHTML(s){this.options=[{value:'',textContent:'利用しない'}];this.value='';},appendChild(o){this.options.push(o)}};
const coupons=[{id:'repeat',title:'リピート割引',discount_amount:1000,eligibility:'repeat'},{id:'all',title:'全員割引',discount_amount:500,eligibility:'all'},{id:'expired',title:'期限切れ',discount_amount:500,end_on:'2025-01-01',eligibility:'all'}];
const dSel={value:'2026-12-22'};
const quoteOf=()=>({p_total_amount:14000});
const document={createElement(){return {}}};
'''
checks=r'''
assert.match(inp(['eligibility','適用対象','coupon-eligibility'],'repeat'),/value="repeat" selected/);
assert.match(reservationPriceLines(r).join(' '),/仮クーポン.*SMS確認後/);
assert.match(reservationPriceLines({...r,requested_coupon_state:'rejected'}).join(' '),/適用なし/);
assert.match(reservationPriceLines({...r,requested_coupon_state:'approved',discount_amount:1000}).join(' '),/適用条件確認済み/);
refreshCoupons();
assert.equal(couponSel.options.length,3);
assert.match(couponSel.options[1].textContent,/2回目以降・仮適用/);
assert.doesNotMatch(couponSel.options[2].textContent,/仮適用/);
couponSel.value='repeat';assert.equal(selectedCoupon().discount_amount,1000);
console.log('Admin coupon condition selector, provisional labels, and customer coupon options passed');
'''
with tempfile.NamedTemporaryFile(suffix='.cjs',mode='w') as f:
    f.write(fixture+'\n'+admin_code+'\n'+inp_code+'\n'+coupon_code+'\n'+checks);f.flush()
    subprocess.run(['node',f.name],check=True)
