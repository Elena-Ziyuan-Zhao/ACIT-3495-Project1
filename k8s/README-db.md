# Database layer + post on Kubernetes (owner: Elena)

| File | What |
|---|---|
| `mysql.yaml` | headless Service `mysql-db` + StatefulSet (mysql:8.0, 5Gi PVC, non-root, probes) |
| `mongo.yaml` | headless Service `mongo-db` + StatefulSet (mongo:7.0, 2Gi PVC, non-root, probes) |
| `post.yaml` | Service `post:8080` + Deployment (Enter Data web app) |
| `../scripts/k8s-db-setup.sh` | creates Secrets/ConfigMaps from `.env`, applies everything |

**Shared names for teammates** (same DNS names as compose, so app env vars don't change):

- Services: `mysql-db:3306`, `mongo-db:27017`
- Secret `mysql-secret`: `MYSQL_ROOT_PASSWORD`, `MYSQL_DATABASE`, `MYSQL_USER`, `MYSQL_PASSWORD`
- Secret `mongo-secret`: `MONGO_INITDB_ROOT_USERNAME`, `MONGO_INITDB_ROOT_PASSWORD`, `MONGO_APP_USER`, `MONGO_APP_PASSWORD`, `MONGO_URI`

Use them with `secretKeyRef`, e.g. `valueFrom: { secretKeyRef: { name: mysql-secret, key: MYSQL_PASSWORD } }`.

## Run locally (Docker Desktop → Settings → Kubernetes → Enable)

```bash
kubectl config use-context docker-desktop
./scripts/k8s-db-setup.sh --build-post
kubectl port-forward svc/post 8080:8080     # open http://localhost:8080
```

## Cloud

Same commands after switching kubectl context to the cloud cluster. Change the image in
`post.yaml` to the registry image and run `./scripts/k8s-db-setup.sh --with-post`.
PVCs use the cluster's default StorageClass.

## Reset (deletes data)

```bash
kubectl delete -f k8s/post.yaml -f k8s/mysql.yaml -f k8s/mongo.yaml
kubectl delete pvc mysql-data-mysql-db-0 mongo-data-mongo-db-0
```
