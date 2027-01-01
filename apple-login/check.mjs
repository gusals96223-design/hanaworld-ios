// 애플이 우리 로그인 머리말(headers.json)을 아직 받는지 보고, 막혔으면 원작 isideload 의 새 값을 시험해 바꿔 적는다.
// 없는 계정으로 첫 요청(o=init)까지만 보낸다. 비밀번호도 실제 계정도 쓰지 않는다.
// 쓰는 법: node apple-login/check.mjs      끝값 0 = 쓸 수 있음(바꿨으면 headers.json 이 달라짐), 1 = 사람이 봐야 함
import https from 'node:https';
import tls from 'node:tls';
import fs from 'node:fs';
import crypto from 'node:crypto';

const FILE = new URL('./headers.json', import.meta.url);
const UPSTREAM = 'https://raw.githubusercontent.com/nab138/isideload/main/isideload/src/auth/grandslam.rs';
const SERVERS = (process.env.ANISETTE ?? 'mac-ani.jkcoxson.com,ani.iloader.app').split(',');   // 첫째가 앱과 설치기의 기본 서버
const der = fs.readFileSync(new URL('../vendor/isideload/src/assets/apple_root.cer', import.meta.url));
const appleRoot = `-----BEGIN CERTIFICATE-----\n${der.toString('base64').match(/.{1,64}/g).join('\n')}\n-----END CERTIFICATE-----\n`;
const agent = new https.Agent({ ca: [...tls.rootCertificates, appleRoot], keepAlive: false });

// SRP 2048(RFC 5054). A = 2^a mod N 이라야 애플이 받는다.
const N = BigInt('0xAC6BDB41324A9A9BF166DE5E1389582FAF72B6651987EE07FC3192943DB56050A37329CBB4A099ED8193E0757767A13DD52312AB4B03310DCD7F48A9DA04FD50E8083969EDB767B0CF6095179A163AB3661A05FBD5FAAAE82918A9962F0B93B855F97993EC975EEAA80D740ADBF4FF747359D041D5C33EA71D281E446B14773BCA97B43A23FB801676BD207A436C6481F1D2B9078717461A5B9D32E688F87748544523B524B0D57D5EA77A2775D2ECFA032CFBDBF52FB3786160279004E57AE6AF874E7303CE53299CCC041C7BC308D82A5698F3A8D0C38271AE35F8E9DBFBB694B5C803D89F7AE435DE236D525F54759B65E372FCD68EF20FA7111F9E4AFF73');
const pow = (b, e) => { let r = 1n; for (; e; e >>= 1n, b = b * b % N) if (e & 1n) r = r * b % N; return r; };
const ephemeral = () => Buffer.from(pow(2n, BigInt('0x' + crypto.randomBytes(32).toString('hex'))).toString(16).padStart(512, '0'), 'hex').toString('base64');

// 앱과 설치기가 보내는 것과 같은 모양(grandslam.rs base_headers, account.rs)
const full = login => ({
  'Content-Type': 'text/x-xml-plist', Accept: 'text/x-xml-plist',
  'X-Mme-Client-Info': '<MacBookPro17,1> <Mac OS X;27.2.1;26B131> <com.apple.AuthKit/1 (com.apple.akd/1.0)>',
  'User-Agent': 'akd/1.0 CFNetwork/3896.200.61 Darwin/27.2.0', Connection: 'close', ...login,
});
const ok = (k, v) => /^x-(apple|xcode)-[a-z0-9-]+$/i.test(k) && /^[\x20-\x7e]{1,64}$/.test(v);   // grandslam.rs parse_login_headers 와 같은 규칙

const req = (url, headers, body) => new Promise((done, no) => {
  const r = https.request(url, { method: body ? 'POST' : 'GET', agent, timeout: 30000,
    headers: body ? { ...headers, 'Content-Length': Buffer.byteLength(body) } : headers }, res => {
    let s = ''; res.setEncoding('utf8'); res.on('data', d => s += d); res.on('end', () => done(s)); res.on('error', no);
  });
  r.on('timeout', () => r.destroy(new Error('시간 초과'))); r.on('error', no); r.end(body);
});
const doc = x => `<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n<plist version="1.0">${x}</plist>`;
const dict = o => `<dict>${Object.entries(o).map(([k, v]) => `<key>${k}</key>${v}`).join('')}</dict>`;
const str = s => `<string>${s}</string>`;
const pick = (s, k) => s.match(new RegExp(`<key>${k}</key>\\s*<(?:string|integer|data)>([^<]*)<`))?.[1]?.trim();

async function identity(ani, h) {
  const bag = await req('https://gsa.apple.com/grandslam/GsService2/lookup', h);
  const id = crypto.randomBytes(16);
  const dev = id.toString('hex').replace(/^(.{8})(.{4})(.{4})(.{4})(.{12})$/, '$1-$2-$3-$4-$5');
  const ph = { ...h, 'X-Apple-I-MD-LU': crypto.createHash('sha256').update(id).digest('hex'), 'X-Mme-Device-Id': dev };
  const adi = await new Promise((done, no) => {
    const ws = new WebSocket(`wss://${ani}/v3/provisioning_session`);
    const fail = e => { clearTimeout(t); ws.close(); no(e); };
    const t = setTimeout(() => fail(new Error('신분 만들기 시간 초과')), 40000);
    ws.onerror = () => fail(new Error('신분 서버 연결 실패'));
    ws.onclose = () => fail(new Error('신분 서버가 끊음'));
    ws.onmessage = async ev => {
      try {
        const m = JSON.parse(ev.data);
        if (m.result === 'GiveIdentifier') ws.send(JSON.stringify({ identifier: id.toString('base64') }));
        else if (m.result === 'GiveStartProvisioningData') {
          const r = await req(pick(bag, 'midStartProvisioning'), ph, doc(dict({ Header: dict({}), Request: dict({}) })));
          const spim = pick(r, 'spim');
          if (!spim) throw new Error(`신분 시작 거절 ec=${pick(r, 'ec')}`);
          ws.send(JSON.stringify({ spim }));
        } else if (m.result === 'GiveEndProvisioningData') {
          const r = await req(pick(bag, 'midFinishProvisioning'), ph, doc(dict({ Header: dict({}), Request: dict({ cpim: str(m.cpim) }) })));
          const ptm = pick(r, 'ptm'), tk = pick(r, 'tk');
          if (!ptm || !tk) throw new Error(`신분 끝 거절 ec=${pick(r, 'ec')}`);
          ws.send(JSON.stringify({ ptm, tk }));
        } else if (m.result === 'ProvisioningSuccess') { clearTimeout(t); done(m.adi_pb); ws.close(); }
        else throw new Error(`신분 서버 ${m.result}`);
      } catch (e) { fail(e); }
    };
  });
  return { ani, id, dev, adi, gs: pick(bag, 'gsService') };
}

async function init(me, h) {
  const r = await fetch(`https://${me.ani}/v3/get_headers`, { method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ identifier: me.id.toString('base64'), adi_pb: me.adi }), signal: AbortSignal.timeout(30000) }).then(x => x.json());
  if (!r['X-Apple-I-MD']) throw new Error(`신분 서버 ${r.result}`);
  const cpd = { bootstrap: str('true'), icscrec: str('true'), loc: str('en_US'), pbe: str('false'), prkgen: str('true'), svct: str('iCloud'), capp: str('Xcode'),
    'X-Mme-Device-Id': str(me.dev), 'X-Apple-I-MD': str(r['X-Apple-I-MD']), 'X-Apple-I-MD-M': str(r['X-Apple-I-MD-M']) };
  return pick(await req(me.gs, h, doc(dict({ Header: dict({ Version: str('1.0.1') }), Request: dict({
    A2k: `<data>${ephemeral()}</data>`, cpd: dict(cpd), o: str('init'),
    ps: `<array>${str('s2k')}${str('s2k_fo')}</array>`, u: str(`hana-probe-${crypto.randomBytes(5).toString('hex')}@example.com`) }) }))), 'ec');
}

// 여섯 번까지 물어 먼저 세 번 나온 쪽. 애플이 같은 값에도 가끔 다르게 답해(2027-01-01 여덟 번 중 한 번) 한 번으로 정하지 않는다.
// 없는 계정이라 머리말이 통과해도 ec=-1 이 온다. 처음 보는 답은 세지 않는다(모르는 답으로 값을 바꾸지 않게).
async function judge(name, login) {
  let pass = 0, blocked = 0;
  for (let i = 0; i < 6 && pass < 3 && blocked < 3; i++) {
    const ani = SERVERS[i % SERVERS.length];
    try {
      const h = full(login), ec = await init(await identity(ani, h), h);
      if (ec === '-1' || ec === '0') pass++; else if (ec === '-20970' || ec === '-29004') blocked++;
      console.log(`${name} ${ani} ec=${ec}`);
    } catch (e) { console.log(`${name} ${ani} 못 물음: ${e.message}`); }
  }
  return pass === 3 ? 'pass' : blocked === 3 ? 'blocked' : 'unknown';
}
const stop = why => { console.log(`::error::${why}`); process.exit(1); };

const now = JSON.parse(fs.readFileSync(FILE, 'utf8'));
for (const [k, v] of Object.entries(now)) if (!ok(k, v)) stop(`headers.json 의 ${k} 는 앱이 받지 않는 값`);
const state = await judge('지금 값', now);
if (state === 'pass') { console.log('지금 값으로 로그인됨. 바꿀 것 없음'); process.exit(0); }
if (state === 'unknown') stop('애플이 막았는지 알 수 없음(신분 서버 또는 애플이 답하지 않음)');

const src = await fetch(UPSTREAM, { signal: AbortSignal.timeout(30000) }).then(r => r.ok ? r.text() : stop(`원작을 못 읽음 HTTP ${r.status}`));
const next = { ...now };
for (const [, k, v] of src.matchAll(/headers\.insert\(\s*"([^"]+)",\s*HeaderValue::from_(?:static|str)\(\s*"([^"]+)"/g)) if (ok(k, v)) next[k] = v;
if (JSON.stringify(next) === JSON.stringify(now)) stop('애플이 지금 값을 막았는데 원작에 새 값이 아직 없음');
if (await judge('원작 새 값', next) !== 'pass') stop('애플이 지금 값을 막았고 원작 새 값도 통과하지 못함. 로그인 절차가 바뀌었을 수 있음');
fs.writeFileSync(FILE, JSON.stringify(next, null, 2) + '\n');
console.log('새 값으로 바꿈:', JSON.stringify(next));
process.exit(0);
