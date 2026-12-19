// Release candidate for existing GitHub Pages path; kept in private repository until approval.
const SITE="https://piko1551.github.io";
const ROOT="/MooNone-/";
export const isToken = value => typeof value === 'string' && /^[a-f0-9]{64}$/.test(value);
export function pageUrl(value) {
  const url = new URL(value);
  if (url.origin !== SITE || ![ROOT+'admin.html',ROOT+'customer-booking.html'].includes(url.pathname) ||
      url.username || url.password) throw new Error('Unexpected booking page');
  return url;
}
function customerUrl(value) {
  const url=pageUrl(value);
  if(url.pathname!==ROOT+'customer-booking.html')throw new Error('Unexpected customer page');
  return url;
}
export function privateBookingUrl(page, token) {
  if (!isToken(token)) throw new Error('Invalid booking token');
  const url = customerUrl(page);
  url.search = '';
  url.hash = 'token=' + token;
  return url.href;
}
export function readBookingToken(hash) {
  const params = new URLSearchParams(hash.replace(/^#/, ''));
  const values = params.getAll('token');
  return values.length === 1 && isToken(values[0]) ? values[0] : null;
}
// Append a URL to the existing confirmation message without changing its price or date.
export async function prepareConfirmationSms({rpc, reservationId, existingSms, page}) {
  customerUrl(page);
  if (!reservationId || typeof rpc !== 'function' || typeof existingSms !== 'string') throw new Error('Missing booking');
  const match = /^sms:(\+?\d{9,15})&body=(.*)$/.exec(existingSms);
  if (!match) throw new Error('Invalid SMS draft');
  const body = decodeURIComponent(match[2]);
  const {data,error} = await rpc('admin_issue_customer_booking_link', {p_reservation_id:String(reservationId)});
  if (error || !isToken(data)) throw new Error('Link unavailable');
  const link = privateBookingUrl(page, data);
  return 'sms:' + match[1] + '&body=' + encodeURIComponent(body + '\n\nご予約確認・キャンセル申請はこちら（ご本人専用）：\n' + link + '\n※このURLは他の方に共有しないでください。');
}
