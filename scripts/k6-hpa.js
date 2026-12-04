// k6 load test for Project 2 (owner: Lincoln)
// Three scenarios in one run: low demand -> increasing demand -> decreasing demand.
// Load goes to GET /api/stats on the Show Results app (get), which also calls auth-service /verify,
// so it drives both HPAs in k8s/hpa.yaml. Uses an arrival rate (requests per second), so the
// offered load is the same every run, no matter how fast the app answers.
//
// Run (k6 installed on your laptop: winget install k6 --source winget):
//   k6 run -e BASE_URL=http://results.<IP>.nip.io -e PASSWORD=<AUTH_SEED_PASSWORD> scripts/k6-hpa.js
// Local Docker Desktop (see k8s/README-hpa.md):
//   k6 run -e BASE_URL=http://results.127.0.0.1.nip.io:8088 -e PASSWORD=<AUTH_SEED_PASSWORD> scripts/k6-hpa.js
//
// Optional: -e USERNAME=demo  -e LOW_RPS=5  -e PEAK_RPS=100
// The summary at the end shows response time, throughput and errors per scenario.
// Total run time: about 13 minutes.
import http from 'k6/http';
import { check, fail } from 'k6';

const BASE_URL = (__ENV.BASE_URL || 'http://results.127.0.0.1.nip.io:8088').replace(/\/+$/, '');
const USERNAME = __ENV.USERNAME || 'demo';
const PASSWORD = __ENV.PASSWORD;
const LOW_RPS = Number(__ENV.LOW_RPS || 5);
const PEAK_RPS = Number(__ENV.PEAK_RPS || 100);

const SCENARIOS = ['low', 'increasing', 'decreasing'];

// Thresholds with an always-true condition make k6 print each metric per scenario in the summary.
const thresholds = { http_req_failed: ['rate<0.05'] };   // the whole run fails if >5% of requests fail
for (const s of SCENARIOS) {
  thresholds[`http_req_duration{scenario:${s}}`] = ['p(95)>=0'];
  thresholds[`http_reqs{scenario:${s}}`] = ['count>=0'];
  thresholds[`http_req_failed{scenario:${s}}`] = ['rate>=0'];
}

export const options = {
  scenarios: {
    // 1. Low demand: steady baseline. The HPA should stay at 1 replica.
    low: {
      executor: 'constant-arrival-rate',
      rate: LOW_RPS, timeUnit: '1s', duration: '2m',
      preAllocatedVUs: 10, maxVUs: 50,
      startTime: '0s',
    },
    // 2. Increasing demand: ramp to the peak over 3 min, hold 3 min. The HPA should scale out.
    increasing: {
      executor: 'ramping-arrival-rate',
      startRate: LOW_RPS, timeUnit: '1s',
      stages: [
        { target: PEAK_RPS, duration: '3m' },
        { target: PEAK_RPS, duration: '3m' },
      ],
      preAllocatedVUs: 50, maxVUs: 300,
      startTime: '2m',
    },
    // 3. Decreasing demand: drop back to low over 1 min, hold 4 min. The HPA should scale in
    //    (60 s stabilization, then 1 Pod every 30 s: 5 -> 1 takes about 3 min).
    decreasing: {
      executor: 'ramping-arrival-rate',
      startRate: PEAK_RPS, timeUnit: '1s',
      stages: [
        { target: LOW_RPS, duration: '1m' },
        { target: LOW_RPS, duration: '4m' },
      ],
      preAllocatedVUs: 50, maxVUs: 300,
      startTime: '8m',
    },
  },
  thresholds,
};

// Log in once through the results site (auth-service has no public address) and
// hand the JWT from its session cookie to every request as a Bearer token.
export function setup() {
  if (!PASSWORD) fail('Set the password: -e PASSWORD=<AUTH_SEED_PASSWORD from .env>');
  const res = http.post(`${BASE_URL}/login`, { username: USERNAME, password: PASSWORD }, { redirects: 0 });
  const cookie = res.cookies.sr_token && res.cookies.sr_token[0];
  if (res.status !== 303 || !cookie) {
    fail(`Login failed (HTTP ${res.status}). Check BASE_URL, USERNAME and PASSWORD.`);
  }
  return { token: cookie.value };
}

export default function (data) {
  const res = http.get(`${BASE_URL}/api/stats`, {
    headers: { Authorization: `Bearer ${data.token}` },
    tags: { name: 'GET /api/stats' },
  });
  check(res, { 'status is 200': (r) => r.status === 200 });
}
