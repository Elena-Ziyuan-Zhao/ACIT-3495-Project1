#!/usr/bin/env bash
# Creates the DB Secrets + init ConfigMaps from your local .env and init files,
# then applies MySQL, Mongo (and optionally post) to the current kubectl context.
#
# Usage (from the repo root):
#   ./scripts/k8s-db-setup.sh                 # secrets, configmaps, mysql, mongo
#   ./scripts/k8s-db-setup.sh --build-post    # also docker-build post and deploy it (local Docker Desktop)
#   ./scripts/k8s-db-setup.sh --with-post     # deploy post with the GHCR image in k8s/post.yaml (cloud)
#
# Secret names agreed with the team: mysql-secret, mongo-secret.
# Values come from .env (never committed); nothing secret is written to the repo.
set -euo pipefail
cd "$(dirname "$0")/.."

[ -f .env ] || { echo "ERROR: .env not found. Copy .env.example to .env and fill it in." >&2; exit 1; }

# Read one KEY=value from .env without sourcing it (values may contain & ? etc.)
envval() { grep -E "^$1=" .env | tail -n1 | cut -d= -f2-; }

need() { [ -n "$(envval "$1")" ] || { echo "ERROR: $1 is empty in .env" >&2; exit 1; }; }
for k in MYSQL_ROOT_PASSWORD MYSQL_USER MYSQL_PASSWORD MONGO_INITDB_ROOT_USERNAME \
         MONGO_INITDB_ROOT_PASSWORD MONGO_APP_USER MONGO_APP_PASSWORD MONGO_URI; do need "$k"; done

echo "Context: $(kubectl config current-context)"

echo "==> Secrets"
kubectl create secret generic mysql-secret \
  --from-literal=MYSQL_ROOT_PASSWORD="$(envval MYSQL_ROOT_PASSWORD)" \
  --from-literal=MYSQL_DATABASE=commute_db \
  --from-literal=MYSQL_USER="$(envval MYSQL_USER)" \
  --from-literal=MYSQL_PASSWORD="$(envval MYSQL_PASSWORD)" \
  --dry-run=client -o yaml | kubectl apply -f -

kubectl create secret generic mongo-secret \
  --from-literal=MONGO_INITDB_ROOT_USERNAME="$(envval MONGO_INITDB_ROOT_USERNAME)" \
  --from-literal=MONGO_INITDB_ROOT_PASSWORD="$(envval MONGO_INITDB_ROOT_PASSWORD)" \
  --from-literal=MONGO_APP_USER="$(envval MONGO_APP_USER)" \
  --from-literal=MONGO_APP_PASSWORD="$(envval MONGO_APP_PASSWORD)" \
  --from-literal=MONGO_URI="$(envval MONGO_URI)" \
  --dry-run=client -o yaml | kubectl apply -f -

echo "==> Init ConfigMaps (same files as Project 1)"
kubectl create configmap mysql-init --from-file=init.sql=mysql/init.sql \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl create configmap mongo-init --from-file=01-init.js=mongo/init/01-init.js \
  --dry-run=client -o yaml | kubectl apply -f -

echo "==> MySQL + Mongo"
kubectl apply -f k8s/mysql.yaml -f k8s/mongo.yaml
kubectl rollout status statefulset/mysql-db --timeout=300s
kubectl rollout status statefulset/mongo-db --timeout=300s

case "${1:-}" in
  --build-post)
    echo "==> Building post image (commute/post:latest)"
    docker build -t commute/post:latest post
    # post.yaml points at the GHCR image; use the image just built instead
    sed -e 's#image: ghcr.io/.*/post:latest#image: commute/post:latest#' \
        -e 's#imagePullPolicy: Always#imagePullPolicy: IfNotPresent#' \
        k8s/post.yaml | kubectl apply -f -
    kubectl rollout restart deployment/post
    ;;
  --with-post)
    kubectl apply -f k8s/post.yaml
    ;;
esac

echo
kubectl get statefulset,deployment,pods,pvc,svc
echo
echo "Done. post readiness needs MySQL only; logging in also needs auth-service (Chenyue)."
