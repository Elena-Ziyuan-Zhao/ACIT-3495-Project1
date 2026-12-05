# Analytics worker on Kubernetes (owner: Taranjot)

| File | What |
| --- | --- |
| `analytics.yaml` | Deployment `analytics` (1 Pod, `Recreate` update mode, heartbeat check) |
| `../analytics/main.py` | Reads MySQL every 15 s and writes route stats into MongoDB |

## How it is set up

- **No `Service`:** nothing calls `analytics`; it only connects out to `mysql-db` and `mongo-db`.
- **Stays at 1 Pod (`strategy: Recreate`):** two workers at once would calculate and write the exact same stats twice, so Kubernetes stops the old Pod before starting a new one.
- **Passwords from Secrets:** gets DB logins from `mysql-secret` and `mongo-secret` (made from `.env` by `scripts/k8s-db-setup.sh`).
- **Locked down + heartbeat check:** runs as a non-root user with a read-only filesystem. Since it has no port to ping, it mounts a tiny memory folder at `/tmp` and updates `/tmp/heartbeat` after every successful run; Kubernetes restarts it if that file gets older than 60 seconds.

## Run and check

Run after `scripts/k8s-db-setup.sh`:

```bash
kubectl apply -f k8s/analytics.yaml
kubectl get pods -l app=analytics
kubectl logs -l app=analytics -f     # prints "route stats updated" every 15 s
```
