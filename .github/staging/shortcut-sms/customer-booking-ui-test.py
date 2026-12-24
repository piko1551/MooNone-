"""Isolated mobile browser test: all HTTP is intercepted; no real SMS or live DB."""
import json, os
from pathlib import Path
from urllib.parse import unquote
from playwright.sync_api import sync_playwright, expect

ROOT=Path(__file__).resolve().parent
URL="https://piko1551.github.io/MooNone-/customer-booking.html"
API="https://zrheibaczldgsiniimgq.supabase.co"
TOKEN="a"*64
CODE="c"*32
base={
    "status":"confirmed","cancellation_state":"none","therapist_name":"<img src=x> テスト",
    "work_date":"2026-12-26","start_time":"01:00:00","end_time":"02:00:00",
    "start_day_offset":1,"end_day_offset":1,"course_minutes":60,
    "oil_type":"ノーマルオイル","total_amount":18000,"discount_amount":1000,
    "can_request_cancel":True,"can_change":True,
}
state=dict(base); calls=[]; external=[]; fail_move=False
with sync_playwright() as p:
    browser=p.chromium.launch(executable_path=os.getenv("CHROMIUM_PATH") or None,args=["--no-sandbox"])
    page=browser.new_page(viewport={"width":390,"height":844},is_mobile=True,has_touch=True,
        user_agent="Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148 Safari/604.1")
    def intercept(route):
        global fail_move
        req=route.request; u=req.url
        if u.startswith("https://piko1551.github.io/MooNone-/"):
            name=u.split("/")[-1].split("?")[0]
            if name=="release-config.mjs":
                return route.fulfill(content_type="text/javascript",body=f'export const API_ORIGIN="{API}"; export const PUBLIC_KEY="synthetic-only";')
            if name in ("customer-booking.html","customer-booking.mjs","booking-link.mjs","customer-booking.css"):
                asset=ROOT/name if (ROOT/name).exists() else ROOT.parents[2]/name
                return route.fulfill(path=str(asset),content_type={"html":"text/html","mjs":"text/javascript","css":"text/css"}[name.rsplit(".",1)[-1]])
        if u.startswith(API+"/rest/v1/rpc/"):
            cors={"access-control-allow-origin":"https://piko1551.github.io","access-control-allow-headers":"apikey, authorization, content-type","access-control-allow-methods":"POST, OPTIONS"}
            if req.method=="OPTIONS": return route.fulfill(status=204,headers=cors)
            args=req.post_data_json; name=u.rsplit("/",1)[-1]; calls.append(name)
            result={}; status=200
            if args.get("p_token")!=TOKEN: status=400
            elif name=="customer_booking_summary": result=dict(state)
            elif name=="customer_booking_change_slots": result=[{"work_date":"2026-12-26","start_minute":840},{"work_date":"2026-12-26","start_minute":840},{"work_date":"2026-12-26","start_minute":900}]
            elif name=="customer_change_booking" and not fail_move:
                assert args["p_work_date"]=="2026-12-26" and args["p_start_minute"]==840
                state.update(start_time="14:00:00",end_time="15:00:00",start_day_offset=0,end_day_offset=0)
                result={"status":"confirmed","work_date":"2026-12-26","start_minute":840,"notice_code":CODE}
            elif name=="customer_request_booking_cancellation":
                state.clear();state.update(status="cancelled")
                result={"status":"cancelled","cancellation_state":"approved","notice_code":CODE}
            else: status=409
            return route.fulfill(status=status,headers=cors,content_type="application/json",body=json.dumps(result))
        external.append(u); route.abort()
    page.route("**/*",intercept)
    page.goto(URL+"#token="+TOKEN)
    expect(page.locator("#notice")).to_contain_text("ご予約が確定")
    expect(page.locator("#booking")).to_contain_text("翌日 01:00")
    expect(page.locator("#booking")).to_contain_text("17,000円")
    assert page.locator("#booking img").count()==0
    assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
    def select_time():
        page.locator("#change-open").click()
        page.locator("#change-date").select_option("2026-12-26")
        assert page.locator("#change-time option").count()==3
        page.locator("#change-time").select_option("840")
    select_time()
    page.once("dialog",lambda d:d.dismiss())
    page.locator("#change-save").click()
    assert "customer_change_booking" not in calls
    page.once("dialog",lambda d:d.accept())
    page.locator("#change-save").click()
    expect(page.locator("#notice")).to_contain_text("予約日時を変更しました")
    expect(page.locator("#booking")).to_contain_text("14:00")
    expect(page.locator("#store-notice")).to_be_visible()
    href=unquote(page.locator("#store-sms").get_attribute("href"))
    assert href.startswith("sms:") and "&body=" in href and "日時変更完了通知" in href and CODE in href
    assert TOKEN not in href
    assert calls.count("customer_change_booking")==1
    page.locator("#cancel").click() # default dismiss
    assert "customer_request_booking_cancellation" not in calls
    page.once("dialog",lambda d:d.accept())
    page.locator("#cancel").click()
    expect(page.locator("#notice")).to_contain_text("キャンセルが完了")
    expect(page.locator("#details")).to_be_hidden()
    expect(page.locator("#cancel")).to_be_hidden()
    href=unquote(page.locator("#store-sms").get_attribute("href"))
    assert "キャンセル完了通知" in href and CODE in href
    assert calls.count("customer_request_booking_cancellation")==1
    state.clear();state.update(base,can_request_cancel=False,can_change=False)
    page.locator("#reload").click()
    expect(page.locator("#details")).to_be_visible()
    expect(page.locator("#cancel")).to_be_hidden()
    expect(page.locator("#change-panel")).to_be_hidden()
    state.update(can_request_cancel=True,can_change=True)
    page.locator("#reload").click()
    expect(page.locator("#change-panel")).to_be_visible()
    select_time();fail_move=True
    page.once("dialog",lambda d:d.accept())
    page.locator("#change-save").click()
    expect(page.locator("#notice")).to_contain_text("変更結果を確認できません")
    expect(page.locator("#store-notice")).to_be_hidden()
    page.locator("#reload").click()
    expect(page.locator("#booking")).to_contain_text("翌日 01:00")
    page.goto(URL+"#token="+"b"*64)
    expect(page.locator("#notice")).to_contain_text("予約を確認できません")
    expect(page.locator("#details")).to_be_hidden()
    before=len(calls)
    page.goto(URL)
    expect(page.locator("#notice")).to_contain_text("予約を確認できません")
    assert len(calls)==before
    assert not external,external
    browser.close()
print("PASS: mobile layout, booking details, discount, escaped content, change/dismiss/failure, cancellation, cutoff UI, private token and SMS draft; all HTTP mocked; no SMS sent")
