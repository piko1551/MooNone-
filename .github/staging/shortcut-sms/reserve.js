/* MOONone お客様側の予約機能
   空き状況取得のタイムアウト・エラー診断版
*/
(function () {
  'use strict';

  var CFG = window.MOON_CONFIG || {};
  if (!CFG.url || !CFG.anon) return;

  var SMS_TO = '07055755034';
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
      '日時とコースを選ぶと、予約内容が入ったSMSが開きます。' +
      'お名前を書いて送信してください。</p>' +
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
        '<p>リピート割引は2回目以降のお客様が対象です。予約時は仮適用、SMS送信元の確認後に確定します。</p>' +
        '<label>ご希望の開始時間<select id="mr-time"></select></label>' +

        '<p class="mr-price" id="mr-price"></p>' +

        '<p class="mr-small">' +
        '※料金はコース料金・指名料・オイル料金の合計です。</p>' +

        '<button class="btn" id="mr-go" type="button" style="margin-top:16px">' +
        'この内容でSMSを作成</button>' +

        '<div id="mr-msg" class="mr-msg" role="status"></div>' +

        '<p class="mr-small">' +
        '※ボタンを押すと、その時間を30分間仮押さえします。' +
        'SMSを送信後、店長が確認して予約確定となります。' +
        '30分以内に送信がない場合、仮押さえは空き枠に戻ります。</p>';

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

      // 予約ボタン
      go.onclick = function () {
        var time = tSel.value;
        if (!time || !busyReady || submitting) return;

        var date = dSel.value;
        var nextDay = tSel.options[tSel.selectedIndex].textContent.includes('（翌日）');
        var cm = Number(cSel.value);
        var p = date.split('-');
        var dt = new Date(+p[0], +p[1] - 1, +p[2]);

        var quote = quoteOf();
        submitting = true;
        [dSel,cSel,oSel,couponSel,tSel].forEach(function(el){el.disabled=true;});
        go.disabled = true;
        msg.textContent = 'お時間を仮押さえしています…';

        fetch(CFG.url + '/rest/v1/rpc/create_shortcut_coupon_hold', {
          method: 'POST',
          headers: {
            apikey: CFG.anon,
            'Content-Type': 'application/json'
          },
          body: JSON.stringify(Object.assign({
            p_therapist_id: id,
            p_work_date: date,
            p_start_time: time,
            p_course_minutes: cm,
            p_coupon_id: couponSel.value || null
          }, quote))
        }).then(function (r) {
          return r.text().then(function (raw) {
            var j = {};

            try {
              j = raw ? JSON.parse(raw) : {};
            } catch (_) {
              j = { raw_response: raw };
            }

            if (!r.ok) {
              var err = new Error(
                j.message || j.error || j.hint ||
                j.details || ('HTTP ' + r.status)
              );

              err.status = r.status;
              err.code = j.code || '';
              err.details = j.details || '';
              err.hint = j.hint || '';
              err.response = raw;

              throw err;
            }

            return j;
          });
        }).then(function (saved) {
          if (!saved || !saved.id || !Number.isInteger(saved.total_amount)) {
            throw new Error('保存済みの予約料金を取得できませんでした。');
          }

          var smsText =
            '【MOONone 予約希望】\n\n' +
            'お名前（ニックネーム可）：\n\n' +
            (typeof saved.shortcut_code==='string' && /^[0-9a-f]{32}$/.test(saved.shortcut_code)?'予約確認コード：'+saved.shortcut_code+'\n':'') +
            'キャスト：' + name + '\n' +
            '希望日：' + (dt.getMonth() + 1) + '/' + dt.getDate() +
            '(' + W[dt.getDay()] + ')\n' +
            '希望時間：' + (nextDay ? '翌' : '') + time + '\n' +
            'コース：' + cm + '分\n' +
            'コース料金：' + yen(saved.course_amount) + '\n' +
            '指名：一律\n' +
            '指名料：' + yen(saved.nomination_fee) + '\n' +
            'オイル：' + saved.oil_type + '\n' +
            'オイル料金：' + yen(saved.oil_fee) + '\n' +
            (saved.discount_amount?'割引：'+saved.discount_reason+' −'+yen(saved.discount_amount)+'\n':'') +
            (saved.requested_coupon_state==='pending'?'仮クーポン：'+saved.requested_coupon_title+' −'+yen(saved.requested_coupon_amount)+'（2回目以降／SMS送信元で確認後に確定）\n割引適用時の予定料金：'+yen(saved.total_amount-Number(saved.requested_coupon_amount))+'\n通常料金：'+yen(saved.total_amount):'合計料金：'+yen(saved.total_amount-Number(saved.discount_amount||0))) + '\n\n' +
            'お名前をご記入のうえ、送信してください。';

          var href =
            'sms:' + SMS_TO +
            (isIOS() ? '&' : '?') +
            'body=' + encodeURIComponent(smsText);

          msg.innerHTML =
            '<b>' + esc(time) +
            ' からの時間を30分間仮押さえしました。</b>' +
            '<p>SMSが開かない場合は下のボタンを押してください。</p>' +
            '<a class="btn" href="' + esc(href) + '">' +
            'SMSアプリを開く</a>';

          location.href = href;

        }).catch(function (e) {
          console.error('[MOONone create_hold error]', e);

          var detail = [
            '予約作成エラー',
            'HTTPステータス：' + (e.status || '不明'),
            'エラーコード：' + (e.code || '不明'),
            'メッセージ：' + (e.message || '不明'),
            '詳細：' + (e.details || 'なし'),
            '補足：' + (e.hint || 'なし'),
            '応答内容：' + (e.response || 'なし')
          ].join('\n');

          msg.innerHTML =
            '<div class="mr-err">予約を作成できませんでした。空き状況を再確認してください。</div>';

          submitting = false;
          [dSel,cSel,oSel,couponSel,tSel].forEach(function(el){el.disabled=false;});
          loadBusy();
        });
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

