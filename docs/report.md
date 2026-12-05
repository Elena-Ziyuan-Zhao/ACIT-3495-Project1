# Technical Report — Commute & Traffic Time Logger

---

## 1. Functionality & Architecture

### 1.1 Services

| Service | Language / base image | Host port | Responsibility |
| --- | --- | --- | --- |
| `post` | Node.js 20 · `node:20-alpine` | 8080 | Login, enter commute duration, write to MySQL |
| `show-results-app` | Node.js · `node:24-alpine` | 8081 | Login, read statistics from MongoDB |
| `auth-service` | Node.js | internal | Verify credentials (bcrypt), issue and verify JWTs |
| `analytics` | Python 3.11 | internal | Every 15 s: aggregate MySQL → upsert MongoDB |
| `mysql-db` | `mysql:8.0` | internal | Users, routes, raw commute logs |
| `mongo-db` | `mongo:7.0` | internal | Aggregated route statistics |

Two languages are used: Node.js and Python.

### 1.2 Networks

| Network | Members | Purpose |
| --- | --- | --- |
| `frontend-net` (bridge) | post, show-results-app | Lets the two web apps publish their host ports (8080, 8081). Nothing else is attached, so no other service is reachable from outside. |
| `backend-net` (`internal: true`) | post, show-results-app, auth-service, analytics, mysql-db, mongo-db | All service-to-service traffic. Marked internal, so it has no route to the host or the internet. |

### 1.3 Data model

- **MySQL `commute_db`**: stores commute_log, users and route

`commute_log`: the log info itself

![screenshot - commute_log schema](evidence/mysql_log_schema.png)

`users`: stores the user info for authentication

![screenshot - users schema](evidence/users_schema.png)

`route`: the sample route for the traffic

![screenshot - routes](evidence/dummy_routes.png)

### 1.4 Workflow

> Start from a clean state (`docker compose down -v && docker compose up -d --build`).
>
> 1. `01-login.png` — <http://localhost:8080> redirects to the login page
> 2. `01-entry.png` — after logging in, the form with a saved trip in "Your recent trips"
> 3. `01-results.png` — ~15 s later, <http://localhost:8081> showing the statistics table

![Login page](evidence/01-login.png)
![Entering a commute](evidence/01-entry.png)
![Results page](evidence/01-results.png)

---

## 2. Docker & Optimization

### 2.1 Before / after (enter-data service `post`)

Same code, built with `docker build --no-cache` both times.

| | Before | After |
| --- | --- | --- |
| Base image | `node:20` (Debian) | `node:20-alpine` |
| Build | single stage, `npm install` | multi-stage, `npm ci --omit=dev` |
| User | root | non-root `node` |
| **Image size** | **1.59 GB** | **205 MB (−87%)** |
| **Build time** | **14.5 s** | **7.5 s (−48%)** |

![Build time before](evidence/02-build-before.png)
![Build time after](evidence/02-build-after.png)
![Image size](evidence/02-image-size.png)

### 2.2 Why it is smaller

- **Multi-stage build:** stage 1 installs production dependencies only; stage 2 starts from a clean
  image and copies in just `node_modules` and `src/`, so the npm cache and install leftovers never
  reach the final image.
- **Alpine base:** about 130 MB instead of about 1.1 GB for Debian; this is most of the saving.
- **`.dockerignore` and layer order:** tests, README, `.env` and `node_modules` stay out of the build
  context, and `package.json` is copied before the code so the dependency layer is reused when only
  code changes.

Resource limits for every service are listed and justified in 6.1.

## 3. Security

### 3.1 Secret handling

- All credentials come from environment variables; Compose reads them from `.env`.
- `.env` is in `.gitignore`; only `.env.example` with `change_me` placeholders is committed.
- CI uses GitHub Actions Secrets / `GITHUB_TOKEN`; no credentials appear in the workflow file.
- `auth-service` refuses to start if `JWT_SECRET` is shorter than 32 characters.

![Secret handling](evidence/03-secrets.png)

### 3.2 Private internal services

Only the two web apps publish ports. `backend-net` is `internal: true`, so even the
databases cannot make outbound internet connections.

![Only two ports published](evidence/03-ports.png)

### 3.3 Least privilege

- Custom images run as a non-root user.
- Applications connect with dedicated database users (`commute_app`, `analytics_user`), not root.
- Core services are running with read_only previledge

![Non-root containers](evidence/03-nonroot.png)

![Non-root containers](evidence/03-read_only.png)

### 3.4 Access control: JWT + httpOnly cookie

The web apps never check passwords themselves. Only `auth-service` reads the `users` table,
and it has no host port.

```text
Browser --POST /login--> web app --POST /login--> auth-service --> MySQL users (bcrypt hash)
Browser <--Set-Cookie--- web app <--{token}------ auth-service      (JWT, 1 hour)

Browser --GET / + cookie--> web app --GET /verify (Bearer token)--> auth-service
                            200 {user}: show the page
                            401: clear the cookie, redirect to /login
```

1. Passwords are stored as bcrypt hashes. An unknown username is checked against a dummy hash,
   so response time does not reveal whether the user exists. A wrong username and a wrong
   password show the same message: "Invalid username or password."
2. On login, `auth-service` returns a signed JWT (HS256, issuer-checked, 1-hour expiry).
   Only `auth-service` has `JWT_SECRET`, so the web apps cannot create or change a token.
3. The web app stores the token in an httpOnly cookie (flags below).
4. Every protected page reads the cookie and calls `/verify`. An invalid or expired token clears
   the cookie and redirects to `/login`. Logout also clears the cookie.
5. If `auth-service` is down, the request is refused (503), so the system fails closed (see 5.2).

| Cookie flag | post (:8080) | show-results-app (:8081) | Why |
| --- | --- | --- | --- |
| `HttpOnly` | yes | yes | JavaScript on the page cannot read the token, so an XSS bug cannot steal it |
| `SameSite` | `Strict` | `Lax` | Strict: never sent from other sites. Lax: from other sites, only sent on a plain link click (GET). Protects against CSRF |
| `Max-Age` | 3600 s | 3600 s | The cookie expires together with the token |
| `Secure` | no | off by default (`COOKIE_SECURE`) | The apps run on plain HTTP on localhost; it should be turned on behind HTTPS |
| Name | `token` | `sr_token` | Browsers share cookies across ports, so different names keep the two logins separate |

**Trade-off:** `/verify` checks the signature and expiry without a database lookup, so token checks
keep working while MySQL is down. The downside is that a token cannot be cancelled
before it expires, which is why the expiry is kept short (1 hour).

![Access control](evidence/03-access-denied.png)

### 3.5 Vulnerability scan

Tools used - Trivy

**Image scanned:** `auth-service` — the most security-sensitive service, since it handles
passwords and signs tokens.

![Trivy scan](evidence/03-trivy.png)

Result: 0 HIGH and 0 CRITICAL vulnerabilities.

---

## 4. Reliability

### 4.1 Health checks

Every service has a health check that tests whether it can actually do its job, not just whether
the process is running.

| Service | Health check | Healthy means | Interval |
| --- | --- | --- | --- |
| `mysql-db` | `mysqladmin ping` | MySQL accepts connections | 10 s |
| `mongo-db` | `mongosh` `db.adminCommand('ping')` | MongoDB answers | 10 s |
| `auth-service` | `GET /health` | The app runs **and** `SELECT 1` on MySQL works | 10 s |
| `post` | `GET /health` | The app runs **and** `SELECT 1` on MySQL works | 15 s |
| `show-results-app` | `GET /health` | The app runs **and** MongoDB answers a ping | 10 s |
| `analytics` | Heartbeat file age | A run (read MySQL, write MongoDB) succeeded in the last 60 s | 15 s |

How they are used:

- **Start-up order:** `depends_on: condition: service_healthy` starts the databases first, then
  `auth-service` and `analytics`, then the two web apps, so no service starts before what it needs.
- **Visible failures:** when a dependency goes down, the services that need it turn `unhealthy` in
  `docker compose ps` (see 5.1), which points straight to the cause.
- **Recovery:** all services use `restart: unless-stopped`, and the apps reconnect on their own once
  the dependency is back, so they return to `healthy` without a restart.

## 5. Failure test

### 5.1 Failure test 1 — MySQL stops

**What we did:** stopped MySQL while a user was logged in, tried to save a commute, then restarted MySQL.

1. `docker compose stop mysql-db` — MySQL goes down.
2. Submitting a commute on :8080 shows a friendly page: "The database is temporarily unavailable". The app does not crash.
3. `docker compose logs post` shows a JSON error with `code: ENOTFOUND`. While MySQL is stopped, its hostname `mysql-db` disappears from Docker's internal DNS. The log contains no stack trace and no passwords.
4. `docker compose ps` shows `post` as `unhealthy`, because its `/health` check also tests the database. `auth-service` turns `unhealthy` too, since it needs MySQL to look up users.
5. `docker compose start mysql-db` — MySQL comes back.
6. Within about 15 seconds both services return to `healthy`, and a new commute saves successfully

`post` uses a MySQL connection pool. When a query fails, the pool drops the broken connection, and the next request opens a new one. Once MySQL is back, the app works again on its own.

![MySQL down](evidence/05-mysql-down.png)
![Logs](evidence/05-mysql-logs.png)
![Recovered](evidence/05-mysql-recovered.png)

### 5.2 Failure test 2 — auth-service stops

**What we did:** stopped the authentication service while a user was logged in, then restarted it.

1. `docker compose stop auth-service` — auth-service goes down.
2. Refreshing :8080 shows "The authentication service is temporarily unavailable" (HTTP 503).
3. `docker compose start auth-service` — auth-service comes back.
4. Refreshing :8080 works again, and the user is still logged in.

Every page checks the token with auth-service. If the token cannot be checked, the app refuses the request instead of letting the user in — the system fails closed. After the restart the existing token is still valid, because it is signed with the same `JWT_SECRET`, so users do not need to log in again.

![Auth down](evidence/05-auth-down.png)

![Auth recovered](evidence/05-auth-recovered.png)

---

### 5.3 Failure test 3 — analytics stops

**What we did:** stopped the analytics worker, entered a commute, then restarted it.

1. `docker compose stop analytics`, then saved a new commute on :8080: it saves normally, because the
   enter-data app writes straight to MySQL.
2. :8081 keeps showing the last calculated stats (Burnaby to BCIT: 2 trips).
3. `docker compose start analytics`: within about 20 seconds it recalculates from all rows in MySQL
   and the missed trips appear (Burnaby to BCIT: 4 trips). Nothing is lost.

![Analytics down](evidence/05-analytics-down.png)
![Analytics recovered](evidence/05-analytics-recovered.png)

### 5.4 Persistence

**What we did:** deleted both database containers and recreated them.

1. Counted the saved commutes: 8 trips.
2. `docker compose rm -sf mysql-db mongo-db` removed both containers; `docker compose up -d` created new ones.
3. Counted again: still 8 trips.

The data lives in the named volumes `mysql-data` and `mongo-data`, not inside the containers, so it
survives container recreation. Only `docker compose down -v` deletes it.

![Persistence](evidence/05-persistence.png)

## 6. Performance & Observability

### 6.1 Resource Limits & Justification

Resource limits are defined in `compose.yaml` to prevent container "noisy neighbour" issues, guard against memory leaks, and protect the host from resource exhaustion:

| Service | CPU Limit | Memory Limit | Justification |
| --- | --- | --- | --- |
| `mysql-db` | `1.0` | `1024m` | Relational database; requires sufficient memory for InnoDB buffer pool, index caching, and connection management. |
| `mongo-db` | `0.5` | `512m` | Document store for route statistics; capped with `--wiredTigerCacheSizeGB 0.25` (256 MB cache) to keep memory footprint predictable. |
| `auth-service` | `1.0` | `256m` | Handles bcrypt password hashing (computationally intensive) and high-concurrency JWT signature verification. |
| `post` | `0.5` | `256m` | Node.js web application; manages user input validation, HTML rendering, and MySQL connection pooling (up to 10 connections). |
| `show-results-app` | `1.0` | `256m` | Node.js frontend; serves authenticated API/dashboard queries and maintains in-memory statistics cache. |
| `analytics` | `0.5` | `256m` | Python background worker; lightweight periodic aggregator sleeping 15 seconds between runs. |

### 6.2 Load Testing Methodology

- **Tool:** Custom Node.js load test runner (`scripts/load-test.js`) executed inside the container network.
- **Workload:** 500 HTTP requests with a concurrency level of 20 (`500 requests, 20 concurrent workers`).
- **Target Endpoint:** `show-results-app` at `http://show-results-app:8081/api/stats` with authenticated `Authorization: Bearer <jwt>`.
- **Metrics Collected:** Throughput (requests/sec), Average Latency (ms), 95th Percentile Latency (ms), HTTP Error Rate, and Container Resource Usage via `docker stats`.

### 6.3 Justified Improvements

1. **Improvement 1: In-Memory TTL Caching (`CACHE_TTL_MS=5000`)**
   - *Baseline:* `CACHE_TTL_MS=0`. Every API request executes a round-trip database query to MongoDB (`collection.find().sort().toArray()`).
   - *Justification:* The `analytics-service` only polls and recalculates route statistics once every 15 seconds (`POLL_SECONDS: 15`). Querying MongoDB on every millisecond for data that changes only every 15 seconds wastes database I/O and CPU.
   - *Result:* Setting `CACHE_TTL_MS=5000` caches results in Node.js memory for 5 seconds and deduplicates in-flight requests, cutting average latency and eliminating repetitive MongoDB queries.

2. **Improvement 2: CPU Limit Optimization (`0.5 CPU` → `1.0 CPU` on `show-results-app` and `auth-service`)**
   - *Baseline:* Containers throttled at `cpus: "0.5"`.
   - *Justification:* Under high concurrency (20 simultaneous connections), Node.js event-loop scheduling and JSON serialization were throttled by Linux Completely Fair Scheduler (CFS) quotas.
   - *Result:* Raising the CPU limit to `1.0` eliminated CPU quota throttling spikes, reducing $p95$ tail latency by 62.5% and increasing throughput by +242.4%.

### 6.4 Results & Comparison

| Test Configuration | Total Time (s) | Throughput (req/s) | Throughput Gain | Avg Latency (ms) | Latency Reduction | p95 Latency (ms) | Errors | Status Codes |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **1. Baseline** (No Cache, 0.5 CPU) | 6.22 s | **80.37 req/s** | *Baseline* | 245.49 ms | *Baseline* | 501 ms | 0 (0.0%) | 200: 500 |
| **2. Improvement 1** (5s In-Memory Cache) | 4.12 s | **121.30 req/s** | **+50.9%** | 163.91 ms | **-33.2%** | 299 ms | 0 (0.0%) | 200: 500 |
| **3. Improvement 2** (5s Cache + 1.0 CPU) | 1.82 s | **275.18 req/s** | **+242.4%** | **71.59 ms** | **-70.8%** | **188 ms** | 0 (0.0%) | 200: 500 |

*Summary: Combining in-memory caching with appropriate CPU allocation increased system throughput by **+242.4%** (from 80.37 to 275.18 req/s) and reduced average response latency by **70.8%** (from 245.49 ms down to 71.59 ms) with zero failed requests.*

![docker stats during load test](evidence/06-docker-stats.png)

#### Load Test Evidence by Run

**Run 1: Baseline (No Cache, 0.5 CPU)**
![Run 1 - Baseline load test](evidence/06-loadtest-results-1.png)

**Run 2: Improvement 1 (5s In-Memory Cache, 0.5 CPU)**
![Run 2 - Improvement 1 with cache](evidence/06-loadtest-results-2.png)

**Run 3: Improvement 2 (5s In-Memory Cache + 1.0 CPU)**
![Run 3 - Improvement 2 with cache and 1.0 CPU](evidence/06-loadtest-results-3.png)

### 6.5 Observability & Structured Logging

All services emit structured JSON logs to `stdout` with millisecond request timing:

- Request latencies are captured at the middleware level (`process.hrtime.bigint()`).
- Secrets (passwords, JWT secrets, database connection strings) are sanitized and never logged.

Example structured log entry from `show-results-app`:

```json
{"ts":"2026-10-23T14:16:53.635Z","level":"info","service":"show-results-app","msg":"request","method":"GET","path":"/api/stats","status":200,"duration_ms":12.5}
```

![Structured logs example](evidence/06-structured-logs.png)

## 7. CI/CD Evidence

GitHub Actions (`.github/workflows/docker-image.yml`) runs the unit tests for `auth`, `get`, and `post` on every push, then builds the Docker images and pushes them to GitHub Container Registry (`ghcr.io/elena-ziyuan-zhao/acit-3495-project1/*`) so Kubernetes can pull them directly.

---

## 8. Project 2 — Cloud Deployment & Autoscaling

### 8.1 Cloud Setup & Analytics Worker

In Project 2, we deployed the same six services to an **AWS EKS** cluster (`group5-p2` in `us-east-2`, using two `c7i-flex.large` nodes). Outside users reach the two web apps through one AWS Load Balancer and **Traefik** (`enter.<IP>.nip.io` → `post`, `results.<IP>.nip.io` → `get`). The databases, `auth-service`, and `analytics` stay internal behind Kubernetes `NetworkPolicy` rules.

![Project 2 cloud architecture on AWS EKS](architecture-p2.png)

- **Persistent storage:** `mysql-db` (`5Gi`) and `mongo-db` (`2Gi`) use `StatefulSet`s attached to AWS EBS `gp3` disks, so saved users and commute logs stay safe even if a database Pod restarts.

![Bound EBS gp3 PVCs and PVs](evidence/part-c/01_pvc_bound.png)

- **Analytics worker (`k8s/analytics.yaml`):**
  - **No `Service`, fixed at 1 Pod:** Nothing sends requests to `analytics`; it just reads MySQL and updates MongoDB every 15 seconds. It uses `strategy: Recreate` so two workers never run at the same time and redo the same math.
  - **Health check without a port:** The container runs as a non-root user with a read-only filesystem. It mounts a small `16Mi` memory folder at `/tmp` and updates `/tmp/heartbeat` after each run; Kubernetes restarts the Pod if that file is older than 60 seconds.

---

### 8.2 Part C — How We Tested Autoscaling

We ran a **13-minute load test** from outside the cluster using **k6** (`scripts/k6-hpa.js`) against `http://results.16.59.223.56.nip.io/api/stats`:

- **Why this endpoint tests both autoscalers:** In `k8s/get.yaml`, caching is turned off (`CACHE_TTL_MS="0"`). That forces every request to go through **Traefik → `get` → `auth-service` (`/verify`) + `mongo-db`**, making both `get` and `auth-service` do real work on every call.
- **Autoscaler rules (`k8s/hpa.yaml`):** Both `get` and `auth-service` start at **1 Pod** and can grow up to **5 Pods** whenever average CPU goes above **50%** of their `100m` request:
  - *Scale-out:* Reacts right away (`0 s` wait), adding up to 2 Pods every 15 seconds.
  - *Scale-in:* Waits **60 seconds** of low load first (so Pods do not bounce up and down), then removes 1 Pod every 30 seconds.
- **Three waves in one 13-minute run:**
  1. **Low demand (`0–2 min`):** Steady `5 req/s` baseline.
  2. **Increasing demand (`2–8 min`):** Ramps from `5` to `100 req/s` over 3 minutes, then holds `100 req/s` for 3 minutes.
  3. **Decreasing demand (`8–13 min`):** Drops back to `5 req/s` over 1 minute, then holds `5 req/s` for 4 minutes so we can watch it scale back down.

---

### 8.3 Part C — Load Test Results

| Scenario | Time | Traffic | Total Requests | Pods (`get` / `auth`) | Peak CPU (`get` / `auth`) | Avg Response Time | p95 Response Time | Max Response Time | Failed Requests |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **1. Low demand** | `0–2 min` | **5 req/s** | 600 | `1` / `1` | `20%` / `10%` | **71.95 ms** | **79.57 ms** | 165.19 ms | **0 (0%)** |
| **2. Increasing** | `2–8 min` | **5 → 100 req/s** | 27,450 | **`1 → 5`** / **`1 → 2`** | `72% → 51%` / `67% → 26%` | **72.79 ms** | **103.06 ms** | 374.37 ms | **0 (0%)** |
| **3. Decreasing** | `8–13 min` | **100 → 5 req/s** | 4,349 | **`5 → 1`** / **`2 → 1`** | `4%–15%` / `3%–7%` | **75.64 ms** | **123.79 ms** | 335.01 ms | **0 (0%)** |
| **Full Run** | `13m 01s` | **41.5 req/s avg** | **32,400** | `1 – 5` / `1 – 2` | Target: `50%` | **73.16 ms** | **104.50 ms** | 374.37 ms | **0 (0%)** |

*(Note: In the raw k6 screenshot below, k6 divides each scenario's request count by the whole 13-minute test instead of just that scenario's window. Dividing by each window's length—2 min, 6 min, and 5 min—gives the actual rates shown above.)*

*Summary: Across **32,400 requests** and a **20× jump in traffic** (`5 → 100 req/s`), **0 requests failed** and average response time barely moved (**71.95 ms** vs. **72.79 ms**).*

---

### 8.4 Part C — Screenshots from the Live Run

We watched four terminals side by side during the test: `kubectl get hpa -w` (top-left), `kubectl get pods -w` (top-right), `kubectl top pods` every 15 seconds (bottom-left), and `k6` (bottom-right).

#### 1. Low Demand (`0–2 min`, `5 req/s`)
At `5 req/s`, `get` stayed around `17%–20%` CPU and `auth-service` around `5%–10%`. Both stayed below the `50%` target, so both stayed at **1 Pod**.

![Scenario 1 - Low demand baseline at 1 replica](evidence/part-c/02_low_baseline.png)

#### 2. Increasing Demand — Scaling Out (`2–8 min`, `5 → 100 req/s`)
1. **Ramp starts:** `get` CPU passed `50%` (hitting `72%`), so the HPA started adding `get` Pods right away (`1 → 2`).
2. **Load keeps rising:** `get` grew to **3 Pods** while `auth-service` also passed `50%` (`53%`).
3. **Peak `100 req/s`:** `get` hit its max of **5 Pods** (dropping average CPU per Pod back down to `51%`), and `auth-service` scaled to **2 Pods** (which brought its CPU down to `26%`).

![Scenario 2a - Early ramp scale-out begins](evidence/part-c/03_scaleout_step1.png)
![Scenario 2b - Mid-ramp get at 3 Pods and auth crossing 50%](evidence/part-c/04_scaleout_step2.png)
![Scenario 2c - Peak 100 req/s with 5 get Pods and 2 auth-service Pods](evidence/part-c/05_scaleout_peak5.png)

#### 3. Decreasing Demand — Scaling In (`8–13 min`, `100 → 5 req/s`)
1. **After the 60s wait:** Once traffic dropped back to `5 req/s`, CPU fell to `3%–5%`. After waiting 60 seconds to make sure the rush was really over, `auth-service` dropped `2 → 1` and `get` started stepping down `5 → 4`.
2. **Back to 1 Pod:** `get` removed 1 Pod every 30 seconds (`4 → 3 → 2 → 1`) until only the original `get` Pod and `auth-service` Pod were left.

![Scenario 3a - Scale-in begins after 60s cooldown](evidence/part-c/06_scalein_start.png)
![Scenario 3b - Scale-in completed back to 1 replica](evidence/part-c/07_scalein_done.png)

#### Final `k6` Output & HPA Event History
After the run finished, `kubectl describe hpa` showed every scale-up and scale-down step alongside the final `k6` summary:

![Final k6 summary output](evidence/part-c/08_k6_summary.png)
![kubectl describe hpa get events](evidence/part-c/09_describe_hpa_get.png)
![kubectl describe hpa auth-service events](evidence/part-c/10_describe_hpa_auth.png)

---

### 8.5 Part C — Analysis & Discussion

1. **Did the backend scale out and scale in? What proves it?**
   - **Yes.** `kubectl describe hpa get` (`09_describe_hpa_get.png`) logs every step: `get` scaled out `1 → 2 → 3 → 4 → 5` when CPU went above `50%`, then scaled back in `5 → 4 → 3 → 2 → 1` (one Pod every 30 seconds: `9m51s → 9m21s → 8m51s → 8m21s`) after the 60-second cooldown.
   - `auth-service` (`10_describe_hpa_auth.png`) scaled `1 → 2` and back `2 → 1`. It only needed 2 Pods instead of 5 because checking a token in memory (`/verify`) takes much less CPU than `get` querying MongoDB and building JSON responses.

2. **Did scaling help handle more traffic?**
   - **Yes.** One `get` Pod is capped at `0.5` CPU (`500m`). In Project 1 (`Section 6.4`), a single uncached `0.5` CPU container slowed down to `245.49 ms` average (`501 ms` p95) at `80 req/s`. Spreading the work across **5 `get` Pods** (`2.5` CPUs total) and **2 `auth-service` Pods** let the app handle **`100 req/s`** smoothly at **72.79 ms** average response time with **0 errors**.

3. **How did response time, throughput, and CPU change as load grew?**
   - **Throughput** matched what k6 sent (`5 → 100 → 5 req/s`) with nothing dropped.
   - **CPU per Pod** jumped from `17%–20%` up to `72%` while traffic ramped up, then settled back around `51%` once all 5 `get` Pods were sharing the requests.
   - **Response time** stayed flat on average (`71.95 ms` → `72.79 ms`), while slower requests (`p95` went from `79.57 ms` to `103.06 ms`, max `374 ms`) bumped up briefly during the **15–30 seconds** it took Kubernetes to notice high CPU and start new Pods. When scaling down, Pods finished active requests before closing, keeping errors at `0%`.

4. **What bottlenecks or limits are left?**
   - **Only 1 MongoDB Pod (`mongo-db-0`):** Even with 5 `get` Pods, they all still read from one single MongoDB database capped at `0.5` CPU. If traffic grew much higher (e.g. `300+ req/s`), MongoDB itself would become the bottleneck.
   - **Caching is turned off (`CACHE_TTL_MS=0`):** We turned caching off so CPU would climb during the demo, which means `get` asks MongoDB 100 times per second for stats that only change every 15 seconds. Turning the 5-second cache back on would cut almost all of that database load.
   - **Extra call to `auth-service` on every request:** Every `GET /api/stats` makes an internal call to `auth-service /verify`, adding an extra network step.
   - **Startup delay on sudden spikes:** Because the autoscaler waits to see CPU rise before adding Pods, there is always a short 15–30 second delay before new Pods are ready to help.

