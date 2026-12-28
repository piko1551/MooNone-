import {readFile,writeFile,mkdir} from 'node:fs/promises';
import {resolve} from 'node:path';
const origin='https://lypwrpfzlmxpsfhryrvh.supabase.co';
const key=process.env.MOONONE_ISOLATED_PUBLISHABLE_KEY;
if(!/^sb_publishable_[A-Za-z0-9_-]+$/.test(key||'')) throw Error('Isolated publishable key required');
const out=resolve('.arrival-preview');
await mkdir(out,{recursive:true});
const files=['customer-booking.html','customer-booking.css','customer-booking.mjs','customer-arrival.mjs','booking-link.mjs','cast-shift.html','cast-shift.css','cast-shift.mjs','cast-portal.mjs','cast-arrival.mjs'];
for(const name of files){
 let data=await readFile(name,'utf8');
 if(name==='customer-booking.mjs') data=data.replace(/sms:/g,'disabled-sms:');
 if(name==='booking-link.mjs') data=data.replaceAll('https://piko1551.github.io','https://invalid.example');
 if(data.includes('zrheibaczldgsiniimgq')) throw Error('Production reference: '+name);
 if(name.endsWith('.html')) data=data.replace(/<head>/i,'<head><meta http-equiv="Content-Security-Policy" content="default-src self; connect-src https://lypwrpfzlmxpsfhryrvh.supabase.co; script-src self; style-src self unsafe-inline; img-src self data:">'.replace(/self/g,"'self'").replace(/unsafe-inline/g,"'unsafe-inline'").replace(/data:/g,"data:"));
 await writeFile(resolve(out,name),data);
}
await writeFile(resolve(out,'release-config.mjs'),'export const API_ORIGIN='+JSON.stringify(origin)+';\nexport const PUBLIC_KEY='+JSON.stringify(key)+';\n');
console.log('Isolated preview built; no deployment performed.');
