/* MOONone お客様側の予約機能
   SMS認証・自動確定の隔離候補
*/
(function () {
  'use strict';

  var CFG = window.MOON_CONFIG || {};
  if (!CFG.url || !CFG.anon) return;

  var LEAD_MIN = 30;
  var BUFFER = 15;

  var COURSES = [
    [60, 16000],
    [70, 18000],
    [90, 22000],
    [120, 27000],
    [150, 32000]
  ];

  var NOMINATION_TYPE = '本指名';
  var NOMINATION_FEE = 2000;

  var OILS = [
    ['ノーマルオイル', 0],
    ['ディープオイル', 2000],
    ['極みオイル', 3000]
  ];

  var W = '日月火水木金土';

  var pad = function (n) {
    return String(n).padStart(2, '0');
  };

  var esc = function (t) {
    return String(t == null ? '' : t).replace(/[&<>"']/g, function (c) {
      return {
        '&': '&amp;',
        '<': '&lt;',
        '>': '&gt;',
        '"': '&quot;',
        "'": '&#39;'
      }[c];
    });
  };

  var yen = function (n) {
    return Number(n).toLocaleString('ja-JP') + '円';
  };

  var mins = function (t) {
    var m = /^(\d{1,2}):(\d{2})/.exec(t || '');
    return m ? Number(m[1]) * 60 + Number(m[2]) : 0;
  };

  var hm = function (n) {
    n = ((n % 1440) + 1440) % 1440;
    return pad(Math.floor(n / 60)) + ':' + pad(n % 60);
  };

  var ymd = function (d) {
    return d.getFullYear() + '-' +
      pad(d.getMonth() + 1) + '-' +
      pad(d.getDate());
  };

  var jstNow = function () {
    return new Date(
      new Date().toLocaleString('en-US', {
        timeZone: 'Asia/Tokyo'
      })
    );
  };

  var dateDiff = function (a, b) {
    var aa = a.split('-').map(Number);
    var bb = b.split('-').map(Number);

    return Math.round(
      (Date.UTC(aa[0], aa[1] - 1, aa[2]) -
       Date.UTC(bb[0], bb[1] - 1, bb[2])) / 86400000
    );
  };

  var isIOS = function () {
    return /iPhone|iPad|iPod/.test(navigator.userAgent) ||
      (navigator.platform === 'MacIntel' &&
       navigator.maxTouchPoints > 1);
  };

  // 通信処理：10秒でタイムアウト
  function get(path) {
    var controller = new AbortController();

    var timer = setTimeout(function () {
      controller.abort();
    }, 10000);

    return fetch(CFG.url + '/rest/v1/' + path, {
      headers: {
        apikey: CFG.anon
      },
      signal: controller.signal
    }).then(function (r) {
      return r.text().then(function (raw) {
        var data;

        try {
          data = raw ? JSON.parse(raw) : [];
        } catch (_) {
          data = { raw_response: raw };
        }

        if (!r.ok) {
          var err = new Error(
            data.message ||
            data.error ||
            data.hint ||
            ('HTTP ' + r.status + ' ' + r.statusText)
          );

          err.status = r.status;
          err.code = data.code || '';
          err.details = data.details || '';
          err.hint = data.hint || '';
          err.response = raw;

          throw err;
        }

        return data;
      });
    }).catch(function (e) {
      if (e.name === 'AbortError') {
        throw new Error(
          '通信が10秒以内に完了しませんでした。'
        );
      }

      throw e;
    }).finally(function () {
      clearTimeout(timer);
    });
  }

  // 予約欄デザイン
  var st = document.createElement('style');

  st.textContent =
    '#moon-reserve{margin-top:8px}' +
    '#moon-reserve label{display:block;font-weight:700;font-size:13px;margin-top:14px}' +
    '#moon-reserve input{display:block;width:100%;box-sizing:border-box;padding:12px;border:1px solid var(--line,#e6e0d2);font-size:16px;margin-top:4px;background:#fff;border-radius:0}' +
    '#moon-reserve select{display:block;width:100%;padding:12px;border:1px solid var(--line,#e6e0d2);font:16px inherit;margin-top:4px;background:#fff;border-radius:0}' +
    '#moon-reserve .mr-price{font:600 26px "Cormorant Garamond",serif;color:var(--gold,#a9863f);margin:16px 0 0}' +
    '#moon-reserve .mr-small{font-size:12px;color:#777;margin:8px 0 0}' +
    '#moon-reserve .mr-msg{margin:12px 0 0;font-size:14px}' +
    '#moon-reserve .mr-err{color:#b3261e;white-space:pre-wrap;overflow-wrap:anywhere}' +
    '#moon-reserve .btn{width:100%;border:0;font:inherit;font-weight:700;cursor:pointer;margin-bottom:0}' +
    '#moon-reserve .btn[disabled]{opacity:.45;cursor:default}' +
    '#moon-reserve a.btn{display:block;text-align:center;margin-top:12px}';

  document.head.appendChild(st);

  function mount(pf, id) {
    if (document.getElementById('moon-reserve')) return;

    var h1 = pf.querySelector('h1.page');
    var clone = h1 ? h1.cloneNode(true) : null;
    var name = '';

    if (clone) {
      var sm = clone.querySelector('.sample');
      if (sm) sm.remove();
      name = clone.textContent.trim();
    }

    name = name.replace(/\(.*\)/, '');

    var sec = document.createElement('section');
    sec.id = 'moon-reserve';

    sec.innerHTML =
      '<h2 class="sub">ご予約</h2>' +
      '<p class="mr-small" style="font-size:13px;color:inherit">' +
      '日時・コースを選び、SMS認証を済ませると予約が確定します。</p>' +
      '<div id="mr-body">読み込み中…</div>';

    var prof = document.getElementById('prof');
    var anchor = prof && prof.querySelector('h2.sub');

    if (anchor) {
      anchor.parentNode.insertBefore(sec, anchor);
    } else {
      (prof || pf.parentNode).appendChild(sec);
    }

    var body = sec.querySelector('#mr-body');

    var today = jstNow();
    var first = new Date(today);
    if(today.getHours()<5) first.setDate(first.getDate()-1);
    var from = ymd(first);
    var end = new Date(today);
    end.setDate(end.getDate() + 6);

    get(
      'public_schedule?select=work_date,start_time,end_time' +
      '&therapist_id=eq.' + encodeURIComponent(id) +
      '&work_date=gte.' + from +
      '&work_date=lte.' + ymd(end) +
      '&order=work_date'
    ).then(function (rows) {
      var days = [];
      var seen = {};

      rows.forEach(function (r) {
        if(r.work_date < ymd(today)) {
          var st=mins(r.start_time), en=mins(r.end_time);
          if(en>st || en<=today.getHours()*60+today.getMinutes()) return;
        }
        if (!seen[r.work_date]) {
          seen[r.work_date] = {work_date:r.work_date, shifts:[]};
          days.push(seen[r.work_date]);
        }
        seen[r.work_date].shifts.push(r);
      });

      if (!days.length) {
        body.innerHTML =
          '<p class="mr-small" style="font-size:14px">' +
          '現在ご予約できる出勤日がありません。</p>';
        return;
      }

      ui(days);

    }).catch(function (e) {
      body.innerHTML =
        '<p class="mr-small mr-err" style="font-size:14px">' +
        '出勤情報の取得に失敗しました。\n' +
        'エラー：' + esc(e.message) +
        '</p>';
    });

    function ui(days) {
      body.innerHTML =
        '<label>ご希望日<select id="mr-date">' +
        days.map(function (d) {
          var p = d.work_date.split('-');
          var dt = new Date(+p[0], +p[1] - 1, +p[2]);

          return '<option value="' + esc(d.work_date) + '">' +
            (+p[1]) + '/' + (+p[2]) + '(' + W[dt.getDay()] + ')' +
            '　出勤 ' + d.shifts.map(function(sh){return esc(sh.start_time)+'〜'+esc(sh.end_time);}).join(' / ') + '</option>';
        }).join('') +
        '</select></label>' +

        '<label>コース<select id="mr-course">' +
        COURSES.map(function (c) {
          return '<option value="' + c[0] + '">' +
            c[0] + '分　' + yen(c[1]) + '</option>';
        }).join('') +
        '</select></label>' +

        '<label>指名</label>' +
        '<p class="mr-small">指名料　' + yen(NOMINATION_FEE) + '</p>' +

        '<label>オイル<select id="mr-oil">' +
        OILS.map(function (o, i) {
          return '<option value="' + i + '">' +
            o[0] + '　' + (o[1] ? '+' + yen(o[1]) : '無料') +
            '</option>';
        }).join('') +
        '</select></label>' +

        '<label>クーポン<select id="mr-coupon"><option value="">利用しない</option></select></label>' +
        '<p>リピート割引は2回目以降のお客様が対象です。予約時は仮適用、SMS認証後に確定します。</p>' +
        '<label>ご希望の開始時間<select id="mr-time"></select></label>' +

        '<p class="mr-price" id="mr-price"></p>' +

        '<p class="mr-small">' +
        '※料金はコース料金・指名料・オイル料金の合計です。</p>' +

        '<label>お名前（ニックネーム可）<input id="mr-name" maxlength="80" autocomplete="name" required></label>' +
        '<label>携帯電話番号<input id="mr-phone" type="tel" inputmode="tel" autocomplete="tel" maxlength="32" placeholder="09012345678" required></label>' +
        '<button class="btn" id="mr-go" type="button" style="margin-top:16px">' +
        'SMS認証コードを送信</button>' +

        '<div id="mr-msg" class="mr-msg" role="status"></div>' +

        '<p class="mr-small">' +
        '※SMS認証コードは5分以内に入力してください。認証完了時点の空き状況により、予約が確定できない場合があります。</p>';

      var dSel = body.querySelector('#mr-date');
      var cSel = body.querySelector('#mr-course');
      var tSel = body.querySelector('#mr-time');
      var oSel = body.querySelector('#mr-oil');
      var price = body.querySelector('#mr-price');
      var go = body.querySelector('#mr-go');
      var msg = body.querySelector('#mr-msg');

      var couponSel=body.querySelector('#mr-coupon'), coupons=[];
      function selectedCoupon(){return coupons.find(function(c){return c.id===couponSel.value;});}
      function refreshCoupons(){var prev=couponSel.value;couponSel.innerHTML='<option value="">利用しない</option>';coupons.filter(function(c){return (!c.start_on||c.start_on<=dSel.value)&&(!c.end_on||c.end_on>=dSel.value)&&c.discount_amount<=quoteOf().p_total_amount;}).forEach(function(c){var o=document.createElement('option');o.value=c.id;o.textContent=c.title+' −'+yen(c.discount_amount)+(c.eligibility==='repeat'?'（2回目以降・仮適用）':'');couponSel.appendChild(o);});if(Array.from(couponSel.options).some(function(o){return o.value===prev;}))couponSel.value=prev;}
      get('rpc/booking_coupons_v2').then(function(rows){coupons=rows;refreshCoupons();draw();}).catch(function(){couponSel.options[0].textContent='利用しない（取得失敗）';});
      var busy = [];
      var busyReady = false;
      var busyRequest = 0;
      var submitting = false;

      function shiftOf() {
        return days.filter(function (d) {
          return d.work_date === dSel.value;
        })[0];
      }

      function oilOf() {
        return OILS[Number(oSel.value)];
      }

      function quoteOf() {
        var course = COURSES.filter(function (c) {
          return c[0] === Number(cSel.value);
        })[0];

        var oil = oilOf();
        return {
          p_course_amount: course[1],
          p_nomination_type: NOMINATION_TYPE,
          p_nomination_fee: NOMINATION_FEE,
          p_oil_type: oil[0],
          p_oil_fee: oil[1],
          p_total_amount: course[1] + NOMINATION_FEE + oil[1]
        };
      }

      function slots() {
        var day = shiftOf();
        if (!day || !busyReady) return [];
        var cm = Number(cSel.value);

        var now = jstNow();
        var nowDate = ymd(now);
        var nowMin = now.getHours() * 60 + now.getMinutes();

        var nowRelative =
          dateDiff(nowDate, dSel.value) * 1440 + nowMin;

        var earliest = nowRelative + LEAD_MIN;
        var out = [];

        day.shifts.forEach(function(sh){
        var s = mins(sh.start_time), e = mins(sh.end_time);
        if(e <= s) e += 1440;
        for (var t = Math.ceil(s / 15) * 15;
             t + cm <= e;
             t += 15) {

          if (t < earliest) continue;

          var free = busy.every(function (b) {
            var diff = dateDiff(b.work_date, dSel.value);

            var reservationStart =
              diff * 1440 +
              Number(b.start_day_offset || 0) * 1440 +
              mins(b.start_time);

            var reservationEnd =
              diff * 1440 +
              Number(b.end_day_offset || 0) * 1440 +
              mins(b.end_time);

            return !(
              t < reservationEnd + BUFFER &&
              reservationStart < t + cm + BUFFER
            );
          });

          if (free) out.push(t);
        }
        });
        return Array.from(new Set(out)).sort(function(a,b){return a-b;});
      }

      function draw() {
        if (submitting) return;
        refreshCoupons();
        price.textContent = (selectedCoupon()?.eligibility==='repeat'?'割引適用時の予定料金：':'料金：') + yen(quoteOf().p_total_amount-(selectedCoupon()?.discount_amount||0));

        var list = slots();

        tSel.innerHTML = list.length
          ? list.map(function (t) {
              return '<option value="' + hm(t) + '">' +
                hm(t) +
                (t >= 1440 ? '（翌日）' : '') +
                '</option>';
            }).join('')
          : '<option value="">空いている時間がありません</option>';

        go.disabled = submitting || !busyReady || !list.length;
      }

      // 空き状況取得
      function loadBusy() {
        var request = ++busyRequest;
        busyReady = false;
        busy = [];
        go.disabled = true;
        msg.textContent = '空き状況を確認しています…';

        var date = dSel.value;
        var before = new Date(date + 'T00:00:00Z');
        var after = new Date(date + 'T00:00:00Z');

        before.setUTCDate(before.getUTCDate() - 1);
        after.setUTCDate(after.getUTCDate() + 1);

        var fromDate = before.toISOString().slice(0, 10);
        var toDate = after.toISOString().slice(0, 10);

        get(
          'public_busy?select=therapist_id,work_date,start_time,end_time,' +
          'start_day_offset,end_day_offset,course_minutes' +
          '&therapist_id=eq.' + encodeURIComponent(id) +
          '&work_date=gte.' + fromDate +
          '&work_date=lte.' + toDate
        ).then(function (rows) {
          if (request !== busyRequest || date !== dSel.value) return;
          busy = rows;
          busyReady = true;
          msg.textContent = '';
          draw();

        }).catch(function (e) {
          if (request !== busyRequest || date !== dSel.value) return;
          busyReady = false;
          busy = [];
          draw();

          console.error('[MOONone public_busy error]', e);

          msg.textContent = '空き状況を取得できませんでした。再読み込みしてください。';
        });
      }

      dSel.onchange = loadBusy;
      cSel.onchange = draw;
      oSel.onchange = draw;
      couponSel.onchange=function(){price.textContent=(selectedCoupon()?.eligibility==='repeat'?'割引適用時の予定料金：':'料金：')+yen(quoteOf().p_total_amount-(selectedCoupon()?.discount_amount||0));};

      loadBusy();

      // SMS認証：秘密鍵はサーバー側のみ。旧仮押さえRPCには接続しない。
      var nameInput=body.querySelector('#mr-name'),phoneInput=body.querySelector('#mr-phone');
      var attemptId=null,checking=false;
      var detailFields=[dSel,cSel,oSel,couponSel,tSel,nameInput,phoneInput];
      function lockDetails(value){detailFields.forEach(function(el){el.disabled=value;});}
      async function otpCall(action,params){
        var controller=new AbortController(),timer=setTimeout(function(){controller.abort();},45000);
        try{
          var authorization=await window.MOON_OTP_AUTH();
          if(!authorization)throw Error('Administrator session required');
          var response=await fetch(CFG.url+'/functions/v1/sms-booking',{
            method:'POST',headers:{apikey:CFG.anon,Authorization:authorization,'Content-Type':'application/json'},
            body:JSON.stringify(Object.assign({action:action},params)),signal:controller.signal,cache:'no-store'
          });
          var data=await response.json();
          if(!response.ok){var error=new Error('SMS request failed');error.kind=data.error;throw error;}
          return data;
        }finally{clearTimeout(timer);}
      }
      function resetDetails(){
        attemptId=null;submitting=false;checking=false;lockDetails(false);go.hidden=false;loadBusy();
      }
      function showConfirmed(result){
        var total=result.total_amount,discount=result.discount_amount;
        if(!Number.isInteger(total)||!Number.isInteger(discount)||discount<0||discount>total)throw Error('Invalid confirmation');
        msg.replaceChildren();
        var heading=document.createElement('b');heading.textContent='ご予約が確定しました。';msg.append(heading);
        var p=document.createElement('p');p.textContent='確定料金：'+yen(total-discount);msg.append(p);
        if(result.requested_coupon_state==='rejected'){
          var couponNote=document.createElement('p');couponNote.textContent='リピート割引の対象外のため、通常料金でのご予約です。';msg.append(couponNote);
        }
        var note=document.createElement('p');
        note.textContent=result.notification_state==='accepted'?'予約確認用のSMSをご確認ください。届くまで時間がかかる場合があります。':'ご予約は確定していますが、SMSの送信状況は確認できていません。再予約せず、店舗へお問い合わせください。';
        msg.append(note);
        go.hidden=true;lockDetails(true);
      }
      function showCode(){
        go.hidden=true;
        msg.innerHTML='<p>SMSに届いた6桁の認証コードを入力してください。</p>'+
          '<label>認証コード<input id="mr-code" type="text" inputmode="numeric" autocomplete="one-time-code" maxlength="6" pattern="[0-9]{6}"></label>'+
          '<button id="mr-check" type="button" class="btn" style="margin-top:12px">認証して予約を確定</button>'+
          '<button id="mr-status" type="button" class="btn" style="margin-top:8px">予約状況を確認</button>'+
          '<p id="mr-otp-note" role="status"></p>';
        var code=body.querySelector('#mr-code'),check=body.querySelector('#mr-check'),status=body.querySelector('#mr-status'),note=body.querySelector('#mr-otp-note');
        function setChecking(value){checking=value;check.disabled=value;status.disabled=value;code.disabled=value;}
        async function verify(action){
          if(checking||!attemptId)return;
          if(action==='check'&&!/^\d{6}$/.test(code.value.trim())){note.textContent='6桁の数字を入力してください。';return;}
          setChecking(true);note.textContent='予約状況を確認しています…';
          try{
            var data=await otpCall(action,action==='check'?{attempt_id:attemptId,code:code.value.trim()}:{attempt_id:attemptId});
            if(data.status==='confirmed'){showConfirmed(data);return;}
            if(data.status==='booking_not_confirmed'){
              msg.innerHTML='<p>認証は完了しましたが、予約は確定できませんでした。空き状況をご確認ください。</p><button type="button" class="btn" id="mr-restart">予約内容を見直す</button>';
              body.querySelector('#mr-restart').onclick=resetDetails;return;
            }
            note.textContent=data.status==='verification_failed'?'認証できませんでした。コードをご確認ください（最大3回）。':'現在、予約の確定は確認できていません。';
          }catch(e){note.textContent='通信または認証に失敗しました。予約状況を確認し、確定済みの場合は再予約しないでください。';}
          finally{setChecking(false);}
        }
        check.onclick=function(){verify('check');};status.onclick=function(){verify('status');};
        code.focus();
      }
      go.onclick=async function(){
        if(!tSel.value||!busyReady||submitting)return;
        if(!nameInput.value.trim()){msg.textContent='お名前を入力してください。';nameInput.focus();return;}
        var raw=phoneInput.value.normalize('NFKC').trim(),digits=raw.replace(/\D/g,'');
        if(!/^\+?[0-9\s()-]+$/.test(raw)||(raw.startsWith('+')&&!digits.startsWith('81'))||!(/^(0[789]0\d{8}|81[789]0\d{8})$/.test(digits))){msg.textContent='携帯電話番号をご確認ください。';phoneInput.focus();return;}
        submitting=true;lockDetails(true);go.disabled=true;msg.textContent='認証コードを送信しています…';
        try{
          var data=await otpCall('start',{name:nameInput.value.trim(),phone:raw,therapist:String(id),date:dSel.value,time:tSel.value,minutes:Number(cSel.value),oil:oilOf()[0],coupon:couponSel.value||null});
          if(data.status!=='code_requested'||typeof data.attempt_id!=='string'||! /^[0-9a-f-]{36}$/i.test(data.attempt_id))throw Error('Invalid attempt');
          attemptId=data.attempt_id;showCode();
        }catch(e){
          submitting=false;lockDetails(false);go.disabled=false;
          msg.textContent=e.kind==='rate_limited'?'SMSの送信回数が上限に達しました。時間をおいてお試しください。':'認証の開始を確認できませんでした。通信状況を確認し、時間をおいてお試しください。';
        }
      };
    }
  }

  function tryMount() {
    var pf = document.querySelector('#prof .pf');

    if (!pf || document.getElementById('moon-reserve')) return;

    var id = window.__PID ||
      new URLSearchParams(location.search).get('id');

    if (id) mount(pf, id);
  }

  new MutationObserver(tryMount).observe(
    document.documentElement,
    {
      childList: true,
      subtree: true
    }
  );

  tryMount();
})();
