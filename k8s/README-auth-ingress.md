# auth, Ingress and security on Kubernetes (owner: Chenyue)

| File | What |
| --- | --- |
| `auth.yaml` | Service `auth-service:3000` (internal only) + Deployment |
| `ingress.yaml` | one entry point for both web apps: `enter.<IP>.nip.io` → post, `results.<IP>.nip.io` → get |
| `network-policy.yaml` | which Pods are allowed to talk to auth, MySQL and Mongo |
| `../scripts/k8s-auth-setup.sh` | creates Secret `auth-secret` from `.env`, applies auth + network policies |
| `../scripts/k8s-ingress-setup.sh` | installs Traefik with Helm, applies the Ingress with the right IP |

Starter files for the rest of the team (same style, change whatever you want):
`get.yaml` + `hpa.yaml` (Lincoln), `analytics.yaml` (Taranjot), `cloud/` (Alex).

## Images

GitHub Actions already pushes every service to GHCR on each push to main, and the images are public,
so the cluster can pull them with no login:
`ghcr.io/elena-ziyuan-zhao/acit-3495-project1/<auth|post|get|analytics>:latest`
(`post.yaml` uses the GHCR image too; `k8s-db-setup.sh --build-post` swaps in a local build for Docker Desktop.)

## Run it (any cluster)

```bash
bash scripts/k8s-db-setup.sh            # Elena: secrets, MySQL, Mongo
bash scripts/k8s-auth-setup.sh          # auth + network policies
kubectl apply -f k8s/post.yaml -f k8s/get.yaml -f k8s/analytics.yaml
kubectl apply -f k8s/hpa.yaml
bash scripts/k8s-ingress-setup.sh       # on minikube: add --nodeport
```

The last script prints the two links. Log in with the user from `.env` (`AUTH_SEED_USERNAME` / `AUTH_SEED_PASSWORD`).
Each site has its own login, same as Project 1.

Why hostnames and not paths: post and get both use `/` and `/login`, so `/enter` and `/results`
would break their redirects. nip.io is a free DNS that points `anything.1.2.3.4.nip.io` at `1.2.3.4`,
so we don't need to buy a domain.

## Security

- **No passwords in git.** DB passwords, the JWT key and the demo login are Kubernetes Secrets,
  made from `.env` when you run the scripts.
- **Only the two web apps are public.** auth, MySQL and Mongo have no outside address.
- **Network policies** (like `backend-net` in compose): nothing gets in by default, then
  only post and get can reach auth, only post / auth / analytics can reach MySQL,
  and only get / analytics can reach Mongo.
  On EKS this needs `enableNetworkPolicy` on the vpc-cni addon (already in `cloud/eks-cluster.yaml`).
- **Locked-down containers.** Not root, read-only filesystem, no extra Linux permissions,
  no Kubernetes API token, CPU and memory limits.
- **Traefik instead of ingress-nginx.** ingress-nginx was retired in March 2026, so it doesn't get security fixes anymore.

## Health checks

- **readiness** calls `/health`, which pings the database. If the DB is down, the Pod stops getting traffic.
- **liveness** only checks that the port is open, so a DB outage doesn't make Kubernetes restart the app over and over.
- analytics has no port, so its liveness check looks at a heartbeat file it updates after every successful run.
