// Server-side only. Never import this module from a public booking page.
export function normalizeMobile(value) {
  const raw = String(value ?? '').normalize('NFKC').trim();
  if (!/^\+?[0-9\s()-]+$/.test(raw)) throw new Error('INVALID_MOBILE');
  let digits = raw.replace(/\D/g, '');
  if (raw.startsWith('+') && !digits.startsWith('81')) throw new Error('INVALID_MOBILE');
  if (/^0[789]0\d{8}$/.test(digits)) digits = '81' + digits.slice(1);
  if (!/^81[789]0\d{8}$/.test(digits)) throw new Error('INVALID_MOBILE');
  return digits;
}

const requestIdPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export function createVonage({apiKey, apiSecret, fetchImpl = fetch}) {
  if (!apiKey || !apiSecret) throw new Error('SMS_CONFIGURATION_MISSING');
  const authorization = 'Basic ' + btoa(apiKey + ':' + apiSecret);
  async function request(url, body, mode) {
    let response, data;
    try {
      response = await fetchImpl(url, {
        method: 'POST', redirect: 'error',
        headers: {Authorization: authorization, 'Content-Type': mode === 'sms' ? 'application/x-www-form-urlencoded' : 'application/json'},
        body: mode === 'sms' ? new URLSearchParams(body) : JSON.stringify(body),
        signal: AbortSignal.timeout(12000),
      });
      data = await response.json();
    } catch {
      // A timeout is ambiguous. No automatic retry (could send/charge twice).
      throw new Error('SMS_PROVIDER_OUTCOME_UNKNOWN');
    }
    if (!response.ok) throw new Error('SMS_PROVIDER_REJECTED');
    return {status:response.status, data};
  }
  return {
    async startVerification(phone) {
      const to = normalizeMobile(phone);
      const {status,data} = await request('https://api.nexmo.com/v2/verify/', {
        brand:'MOONone', locale:'ja-jp', code_length:6, channel_timeout:300,
        fraud_check:true, workflow:[{channel:'sms',to}],
      },'verify');
      if (status !== 202 || !requestIdPattern.test(data?.request_id ?? '')) throw new Error('SMS_PROVIDER_OUTCOME_UNKNOWN');
      return data.request_id;
    },
    async checkVerification(requestId, code) {
      if (!requestIdPattern.test(requestId) || typeof code !== 'string' || !/^\d{6}$/.test(code)) throw new Error('INVALID_CODE_REQUEST');
      const {status,data} = await request('https://api.nexmo.com/v2/verify/' + requestId, {code},'verify');
      if (status !== 200 || data?.status !== 'completed' || data?.request_id !== requestId) throw new Error('VERIFICATION_NOT_COMPLETED');
      return true;
    },
    async sendConfirmation(phone, text) {
      const to=normalizeMobile(phone);
      if (typeof text !== 'string' || !text.trim() || text.length > 320) throw new Error('INVALID_SMS_TEXT');
      const {data} = await request('https://rest.nexmo.com/sms/json',{from:'MOONone',to,text,type:'unicode'},'sms');
      if (!Array.isArray(data?.messages) || !data.messages.length || data.messages.some(m=>String(m.status)!=='0'||typeof m['message-id']!=='string'||!m['message-id'])) throw new Error('SMS_NOT_ACCEPTED');
      // Acceptance is not proof of handset delivery.
      return {accepted:true, messageIds:data.messages.map(m=>m['message-id'])};
    },
  };
}
