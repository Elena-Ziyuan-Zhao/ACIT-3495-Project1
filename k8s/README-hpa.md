# HPA: local rehearsal and demo commands (owner: Lincoln)

| File | What |
|---|---|
| `hpa.yaml` | HPAs for `get` and `auth-service`: 1 -> 5 Pods at 50% CPU |
| `get.yaml` | Show Results app (the main scaling target) |

## What scales and why

Load goes to `GET /api/stats` on the results site. Each request uses CPU in `get` (MongoDB query + JSON)
and calls `auth-service` `/verify`, so both HPAs react to the same test.
`get.yaml` sets `CACHE_TTL_MS=0` on purpose: with the 5 s cache on, CPU stays flat and nothing scales.

## Rehearse locally (Docker Desktop)

Run in Git Bash from the repo root. Numbers differ from the cloud (laptop CPU); use this for practice only.

1. Docker Desktop -> Settings -> Kubernetes -> Enable, then
   `kubectl config use-context docker-desktop`
2. Install metrics-server (EKS has it as an addon; Docker Desktop doesn't):
   ```bash
   kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/latest/download/components.yaml
   kubectl patch deployment metrics-server -n kube-system --type=json \
     -p '[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]'
   kubectl top nodes      # works after about a minute
   ```
3. Deploy everything:
   ```bash
   bash scripts/k8s-db-setup.sh --build-post
   bash scripts/k8s-auth-setup.sh
   kubectl apply -f k8s/get.yaml -f k8s/analytics.yaml -f k8s/hpa.yaml
   bash scripts/k8s-ingress-setup.sh --nodeport
   kubectl port-forward -n traefik svc/traefik 8088:80
   ```
   Open http://results.127.0.0.1.nip.io:8088 and log in with the user from `.env`.

> Don't port-forward to `svc/get` for load testing: port-forward sticks to one Pod, so new replicas
> would never get traffic. Going through Traefik spreads requests over all `get` Pods.

## Evidence to capture (cloud run)

Open four terminals before starting the load test:

```bash
kubectl get hpa -w                                              # 1: replicas + CPU vs target
kubectl get pods -l 'app in (get,auth-service)' -w              # 2: Pods being created / removed
while true; do kubectl top pods -l 'app in (get,auth-service)'; sleep 15; done   # 3: CPU per Pod
# 4: the load test itself (k6 summary: response time, throughput, errors)
```

After each scenario:

```bash
kubectl describe hpa get                                        # "Events": SuccessfulRescale + reason
kubectl get events --field-selector reason=SuccessfulRescale    # timeline of every scale step
```

| Scenario | Screenshot |
| --- | --- |
| 1. Low demand | `get hpa`: 1 replica, CPU below 50%; k6 summary (baseline) |
| 2. Increasing demand | `get hpa`: CPU above 50%, replicas going 1 -> 5; `top pods`; new Pods `Running` |
| 3. Decreasing demand | `get hpa`: CPU drops, after ~60 s replicas go 5 -> 4 -> ... -> 1 |
| All | `describe hpa get` events showing each scale-out and scale-in |

If `k6` is not installed locally, run the load test directly in Docker from the repo root:

```bash
docker run --rm -i \
  -v "$PWD/scripts:/scripts:ro" \
  -e BASE_URL="http://results.<IP>.nip.io" \
  -e USERNAME="$(grep -E '^AUTH_SEED_USERNAME=' .env | cut -d= -f2- | tr -d '\r')" \
  -e PASSWORD="$(grep -E '^AUTH_SEED_PASSWORD=' .env | cut -d= -f2- | tr -d '\r')" \
  grafana/k6 run /scripts/k6-hpa.js
```

## Cloud run summary (AWS EKS `group5-p2`, Part C: Taranjot)

| Scenario | Time | Traffic | Pods (`get` / `auth`) | Avg time | p95 time | Failed |
| --- | --- | --- | --- | --- | --- | --- |
| 1. Low demand | 0–2 min | 5 req/s (600 reqs) | `1` / `1` | 71.95 ms | 79.57 ms | 0% |
| 2. Increasing demand | 2–8 min | 5 → 100 req/s (27,450 reqs) | `1 → 5` / `1 → 2` | 72.79 ms | 103.06 ms | 0% |
| 3. Decreasing demand | 8–13 min | 100 → 5 req/s (4,349 reqs) | `5 → 1` / `2 → 1` | 75.64 ms | 123.79 ms | 0% |

Screenshots are in [`../docs/evidence/part-c/`](../docs/evidence/part-c/) and the write-up is in [`../docs/report.md`](../docs/report.md) (Section 8).

## Reset (local)

```bash
kubectl delete -f k8s/hpa.yaml -f k8s/get.yaml -f k8s/analytics.yaml
helm uninstall traefik -n traefik
```
