#!/usr/bin/env bash
# Creates Secret "auth-secret" from your local .env, then applies auth-service
# and the NetworkPolicies to the current kubectl context.
# Run scripts/k8s-db-setup.sh first (it creates mysql-secret and starts MySQL).
#
# Usage (from the repo root):
#   ./scripts/k8s-auth-setup.sh
#
# Values come from .env (never committed); nothing secret is written to the repo.
set -euo pipefail
cd "$(dirname "$0")/.."

[ -f .env ] || { echo "ERROR: .env not found. Copy .env.example to .env and fill it in." >&2; exit 1; }

envval() { grep -E "^$1=" .env | tail -n1 | cut -d= -f2-; }
for k in JWT_SECRET AUTH_SEED_USERNAME AUTH_SEED_PASSWORD; do
  [ -n "$(envval "$k")" ] || { echo "ERROR: $k is empty in .env" >&2; exit 1; }
done
[ "$(envval JWT_SECRET | tr -d '\n' | wc -c)" -ge 32 ] \
  || { echo "ERROR: JWT_SECRET must be at least 32 characters" >&2; exit 1; }
kubectl get secret mysql-secret >/dev/null \
  || { echo "ERROR: mysql-secret missing. Run scripts/k8s-db-setup.sh first." >&2; exit 1; }

echo "Context: $(kubectl config current-context)"

echo "==> Secret auth-secret"
kubectl create secret generic auth-secret \
  --from-literal=JWT_SECRET="$(envval JWT_SECRET)" \
  --from-literal=AUTH_SEED_USERNAME="$(envval AUTH_SEED_USERNAME)" \
  --from-literal=AUTH_SEED_PASSWORD="$(envval AUTH_SEED_PASSWORD)" \
  --dry-run=client -o yaml | kubectl apply -f -

echo "==> auth-service"
kubectl apply -f k8s/auth.yaml
kubectl rollout status deployment/auth-service --timeout=300s

echo "==> NetworkPolicies"
kubectl apply -f k8s/network-policy.yaml

echo
kubectl get deployment,svc,networkpolicy
