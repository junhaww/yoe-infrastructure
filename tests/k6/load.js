// YoE 부하 테스트 (k6) — 의류 쇼핑몰 구매 흐름
//
// 프로필 (PROFILE)
//   smoke  : 3 RPS 30초. 배포 직후 동작 확인
//   ramp   : 도착률을 단계적으로 올려 한계와 병목을 찾는다 (MAX_RPS, STEPS, STEP_DURATION)
//   steady : 일정 도착률 유지. 장애 주입(S1) 실험에 쓴다 (RATE, DURATION)
//   sale   : 세일 오픈. 몇 초 만에 RATE 까지 오르고 구매 비율이 높다 (RATE, DURATION)
//
// 요청 구성: 상품 상세 60% · 목록 20% · 구매(주문 생성 → 결제) PURCHASE_RATIO(기본 20%, sale 40%)
// 결제는 실제 고객처럼 재시도한다: 503/타임아웃이면 같은 주문으로 최대 3번 다시 결제 (중복 결제가 없어야 한다)
// '결제 완료(200)' 를 받은 주문 번호는 console 로그(PAID <id>)로 남겨 장애 뒤 DB 와 대조한다 (RPO 0 검증)
import http from 'k6/http';
import { check, sleep } from 'k6';
import { Counter } from 'k6/metrics';
import exec from 'k6/execution';

const BASE = __ENV.BASE_URL || 'https://127.0.0.1:8443';
const PROFILE = __ENV.PROFILE || 'smoke';
const RATE = parseInt(__ENV.RATE || '30', 10);
const DURATION = __ENV.DURATION || '3m';
const MAX_RPS = parseInt(__ENV.MAX_RPS || '200', 10);
const STEPS = parseInt(__ENV.STEPS || '5', 10);
const STEP_DURATION = __ENV.STEP_DURATION || '1m';
const USERS = parseInt(__ENV.USERS || '60', 10);
const PRODUCTS = parseInt(__ENV.PRODUCTS || '12', 10);
const VARIANTS = parseInt(__ENV.VARIANTS || '72', 10);
const PASSWORD = __ENV.TEST_PASSWORD || 'yoe-test-1234';
const OUT_DIR = __ENV.OUT_DIR || '.';
const PURCHASE_RATIO = parseFloat(__ENV.PURCHASE_RATIO || (PROFILE === 'sale' ? '0.4' : '0.2'));
const LIST_RATIO = 0.2;

function scenarios() {
  const base = { executor: 'constant-arrival-rate', timeUnit: '1s', preAllocatedVUs: 50, maxVUs: 600 };
  switch (PROFILE) {
    case 'ramp': {
      const stages = [];
      for (let i = 1; i <= STEPS; i += 1) {
        const target = Math.round((MAX_RPS * i) / STEPS);
        stages.push({ target, duration: '10s' });
        stages.push({ target, duration: STEP_DURATION });
      }
      return { ramp: { executor: 'ramping-arrival-rate', startRate: 5, timeUnit: '1s', preAllocatedVUs: 80, maxVUs: 800, stages } };
    }
    case 'steady':
      return { steady: { ...base, rate: RATE, duration: DURATION } };
    case 'sale':
      return {
        sale: {
          executor: 'ramping-arrival-rate', startRate: 0, timeUnit: '1s', preAllocatedVUs: 100, maxVUs: 1000,
          stages: [{ target: RATE, duration: '5s' }, { target: RATE, duration: DURATION }, { target: 0, duration: '5s' }],
        },
      };
    default:
      return { smoke: { ...base, rate: 3, duration: '30s', preAllocatedVUs: 5 } };
  }
}

export const options = {
  scenarios: scenarios(),
  insecureSkipTLSVerify: true,   // 자체 서명 인증서 (과제 환경)
  thresholds: {
    'http_req_failed': ['rate<0.01'],
    'http_req_duration{kind:read}': ['p(95)<300'],
    'http_req_duration{kind:pay}': ['p(95)<1000'],
  },
  summaryTrendStats: ['avg', 'min', 'med', 'p(90)', 'p(95)', 'p(99)', 'max'],
  setupTimeout: '180s',
};

// 업무상 정상 응답: 202(결제 확인 중), 402(카드 거절), 409(재고 없음)는 실패로 세지 않는다
http.setResponseCallback(http.expectedStatuses({ min: 200, max: 299 }, 402, 409));

const paid = new Counter('pay_paid');
const checking = new Counter('pay_checking');
const unavailable = new Counter('pay_unavailable_503');
const payRetries = new Counter('pay_retries');
const orderFail = new Counter('order_create_fail');

export function setup() {
  // 테스트 계정 로그인 (scrypt 비용 때문에 반복 로그인 대신 토큰을 나눠 쓴다)
  const tokens = [];
  for (let i = 1; i <= USERS; i += 1) {
    const email = `user${String(i).padStart(4, '0')}@yoe.test`;
    const r = http.post(`${BASE}/api/auth/login`, JSON.stringify({ email, password: PASSWORD }),
      { headers: { 'Content-Type': 'application/json' }, tags: { kind: 'setup' } });
    if (r.status === 200) tokens.push(r.json('token'));
  }
  if (tokens.length === 0) throw new Error('로그인 실패: 테스트 계정이 아직 만들어지지 않았을 수 있다');
  return { tokens };
}

function rnd(n) { return 1 + Math.floor(Math.random() * n); }

function purchase(token) {
  const h = { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` };
  const o = http.post(`${BASE}/api/orders`, JSON.stringify({ items: [{ variant_id: rnd(VARIANTS), qty: 1 }] }),
    { headers: h, tags: { kind: 'order', name: 'POST /orders' }, timeout: '10s' });
  if (o.status !== 201) { orderFail.add(1); return; }
  const oid = o.json('order_id');
  for (let attempt = 0; attempt < 3; attempt += 1) {
    const key = `k6-${oid}-${attempt}-${exec.vu.idInTest}`;
    const r = http.post(`${BASE}/api/orders/${oid}/pay`, JSON.stringify({ card_token: 'tok_test_ok' }),
      { headers: { ...h, 'Idempotency-Key': key }, tags: { kind: 'pay', name: 'POST /orders/{id}/pay' }, timeout: '15s' });
    if (r.status === 200) { paid.add(1); console.log(`PAID ${oid}`); return; }
    if (r.status === 202) { checking.add(1); console.log(`CHECKING ${oid}`); return; }
    if (r.status === 402) return;
    if (r.status === 503 || r.status === 0) { unavailable.add(1); payRetries.add(1); sleep(1 + attempt); continue; }
    return;
  }
  console.log(`GAVEUP ${oid}`);
}

export default function (data) {
  const token = data.tokens[(exec.vu.idInTest - 1) % data.tokens.length];
  const r = Math.random();
  if (r < PURCHASE_RATIO) {
    purchase(token);
  } else if (r < PURCHASE_RATIO + LIST_RATIO) {
    const res = http.get(`${BASE}/api/products`, { tags: { kind: 'read', name: 'GET /products' }, timeout: '10s' });
    check(res, { 'list 200': (x) => x.status === 200 });
  } else {
    const res = http.get(`${BASE}/api/products/${rnd(PRODUCTS)}`, { tags: { kind: 'read', name: 'GET /products/{id}' }, timeout: '10s' });
    check(res, { 'detail 200': (x) => x.status === 200 });
  }
}

export function handleSummary(data) {
  const m = data.metrics;
  const v = (name, stat) => (m[name] && m[name].values[stat] !== undefined ? m[name].values[stat] : null);
  const brief = {
    profile: PROFILE, base_url: BASE,
    requests: v('http_reqs', 'count'), rps: v('http_reqs', 'rate'),
    error_rate: v('http_req_failed', 'rate'),
    p95_ms: v('http_req_duration', 'p(95)'),
    read_p95_ms: v('http_req_duration{kind:read}', 'p(95)'),
    pay_p95_ms: v('http_req_duration{kind:pay}', 'p(95)'),
    pay_paid: v('pay_paid', 'count'), pay_checking: v('pay_checking', 'count'),
    pay_unavailable_503: v('pay_unavailable_503', 'count'), pay_retries: v('pay_retries', 'count'),
    order_create_fail: v('order_create_fail', 'count'),
    dropped_iterations: v('dropped_iterations', 'count'),
  };
  return {
    stdout: `\n${JSON.stringify(brief, null, 2)}\n`,
    [`${OUT_DIR}/summary.json`]: JSON.stringify(data, null, 1),
    [`${OUT_DIR}/brief.json`]: JSON.stringify(brief, null, 2),
  };
}
