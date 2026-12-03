#!/usr/bin/env bash
# Installs the Traefik Ingress controller with Helm and applies k8s/ingress.yaml
# with nip.io hostnames built from the controller's public IP.
#
# Usage (from the repo root, after the apps are deployed):
#   ./scripts/k8s-ingress-setup.sh               # cloud: LoadBalancer, waits for its public IP
#   ./scripts/k8s-ingress-setup.sh --nodeport    # minikube: NodePort, hostnames use 127.0.0.1
#   HOST_IP=1.2.3.4 ./scripts/k8s-ingress-setup.sh   # use this IP in the hostnames
#
# Why Traefik and not ingress-nginx: the Kubernetes project retired ingress-nginx in March 2026,
# so it gets no more security fixes. Traefik reads the same standard Ingress objects.
set -euo pipefail
cd "$(dirname "$0")/.."

SVC_TYPE=LoadBalancer
[ "${1:-}" = "--nodeport" ] && SVC_TYPE=NodePort

echo "Context: $(kubectl config current-context)"

echo "==> Traefik (Helm, namespace traefik, service type $SVC_TYPE)"
helm repo add traefik https://traefik.github.io/charts >/dev/null 2>&1 || true
helm repo update traefik >/dev/null
helm upgrade --install traefik traefik/traefik --version 43.0.0 \
  --namespace traefik --create-namespace \
  --set service.spec.type="$SVC_TYPE" \
  --wait --timeout 10m

resolve() {   # hostname -> first IPv4 address (getent on Linux, dig elsewhere)
  local ip
  ip=$(getent ahostsv4 "$1" 2>/dev/null | awk 'NR==1 {print $1}')
  [ -z "$ip" ] && ip=$(dig +short "$1" 2>/dev/null | grep -E '^[0-9.]+$' | head -n1)
  echo "$ip"
}

if [ -z "${HOST_IP:-}" ]; then
  if [ "$SVC_TYPE" = "NodePort" ]; then
    HOST_IP=127.0.0.1
  else
    echo "==> Waiting for the load balancer address (AWS ELB DNS can take a few minutes)"
    for _ in $(seq 60); do
      HOST_IP=$(kubectl -n traefik get svc traefik -o jsonpath='{.status.loadBalancer.ingress[0].ip}')
      lb_host=$(kubectl -n traefik get svc traefik -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
      [ -z "$HOST_IP" ] && [ -n "$lb_host" ] && HOST_IP=$(resolve "$lb_host" || true)
      [ -n "$HOST_IP" ] && break
      sleep 10
    done
  fi
fi
[ -n "${HOST_IP:-}" ] || { echo "ERROR: no load balancer IP yet. Rerun later or set HOST_IP." >&2; exit 1; }

SUFFIX="${HOST_IP}.nip.io"
echo "==> Ingress (hosts enter.$SUFFIX, results.$SUFFIX)"
sed "s/__HOST_SUFFIX__/$SUFFIX/g" k8s/ingress.yaml | kubectl apply -f -

echo
kubectl get ingress web
kubectl -n traefik get svc traefik
echo
if [ "$SVC_TYPE" = "NodePort" ]; then
  port=$(kubectl -n traefik get svc traefik -o jsonpath='{.spec.ports[?(@.name=="web")].nodePort}')
  echo "NodePort $port. From your laptop: ssh -L 8088:\$(minikube ip):$port <vm>, then open"
  echo "  Enter Data:   http://enter.$SUFFIX:8088"
  echo "  Show Results: http://results.$SUFFIX:8088"
else
  echo "Enter Data:   http://enter.$SUFFIX"
  echo "Show Results: http://results.$SUFFIX"
fi
