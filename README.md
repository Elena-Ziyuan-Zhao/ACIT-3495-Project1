# Commute & Traffic Time Logger

ACIT 3495 Project 1 (Option 1: Data Collection and Analytics System), Group 4.

Users log their commute times in one web app, an analytics service turns them into
per-route statistics (min, max, average, count), and a second web app shows the results.
Everything runs as Docker containers started with one command.

## Group members

- Lincoln
- Taranjot
- Alexis
- Chenyue
- Ziyuan

## Architecture

```mermaid
flowchart LR
    user((Browser))
    subgraph frontend-net
        post["enter-data app<br/>(post) :8080"]
        get["show-results-app<br/>(get) :8081"]
    end
    subgraph backend-net [backend-net · internal, no internet]
        auth[auth-service :3000]
        mysql[(mysql-db<br/>commute_db)]
        mongo[(mongo-db<br/>analytics_db)]
        analytics[analytics-service]
    end
    user -->|8080| post
    user -->|8081| get
    post -->|/login, /verify| auth
    get -->|/login, /verify| auth
    auth --> mysql
    post -->|INSERT commute_logs| mysql
    analytics -->|every 15 s: MIN/MAX/AVG/COUNT| mysql
    analytics -->|upsert route_stats| mongo
    get -->|read route_stats| mongo
```

| Service (compose name) | Folder | Language | Host port | What it does |
| --- | --- | --- | --- | --- |
| `post` (enter-data app) | `post/` | Node.js / Express | **8080** | Form to log a commute; writes to MySQL `commute_logs` |
| `show-results-app` | `get/` | Node.js / Express | **8081** | Shows per-route statistics from MongoDB |
| `auth-service` | `auth/` | Node.js / Express | none | `POST /login`, `GET /verify` (JWT); users in MySQL |
| `analytics` (container `analytics-service`) | `analytics/` | Python | none | Every 15 s reads MySQL, writes stats to MongoDB |
| `mysql-db` | `mysql/` | MySQL 8.0 | none | `commute_db`: `users`, `routes`, `commute_logs` |
| `mongo-db` | `mongo/` | MongoDB 7.0 | none | `analytics_db.route_stats` |

Only the two web apps publish ports. The databases, auth and analytics are reachable
only on the internal Docker network `backend-net`.

## Prerequisites

- Docker Desktop (Windows/macOS) or Docker Engine with the Compose plugin (`docker compose version` should work).
  On Windows, make sure Docker Desktop is **running** before you use any `docker` command.
- Git
- Free host ports **8080** and **8081**

### 1. Clone the repository

```sh
git clone https://github.com/Elena-Ziyuan-Zhao/ACIT-3495-Project1.git
cd ACIT-3495-Project1
```

### 2. Create your `.env`

`.evn.exmple` is an example of what should have in your `.env` file

1. Copy the `.evn.exmple`
2. rename it as `.env`
3. replace every `change_me` value.

Rules for the values:

| Variable | Rule |
| --- | --- |
| `MYSQL_DATABASE` | Keep `commute_db` (the schema in `mysql/init.sql` uses this name) |
| `JWT_SECRET` | At least 32 characters. Generate one: `node -e "console.log(require('crypto').randomBytes(32).toString('hex'))"` |
| `AUTH_SEED_USERNAME` / `AUTH_SEED_PASSWORD` | The demo login created on startup. Password at least 8 characters |
| `MONGO_URI` | The password inside it must equal `MONGO_APP_PASSWORD`. Special characters must be URL-encoded (`@` becomes `%40`) |

### 3. Build and start everything

```sh
docker compose up -d --build
```

The first build downloads base images and takes a few minutes.

### 4. Use the apps

| App | URL | Login |
| --- | --- | --- |
| Enter Data | <http://localhost:8080> | `AUTH_SEED_USERNAME` / `AUTH_SEED_PASSWORD` from `.env` |
| Show Results | <http://localhost:8081> | same |

1. Log a few commutes in Enter Data.
2. Within about 15 seconds the analytics service updates the statistics.
3. Open Show Results to see min / average / max / trip count per route (the page refreshes every 30 s).

### 6. Shut down

```sh
docker compose down        # -  stop everything, keep the data
docker compose down -v     #  - stop everything and delete all data (fresh start next time)
```

## Project 2: Kubernetes on AWS (EKS)

Project 2 runs the same six services on an EKS cluster, adds Horizontal Pod Autoscalers for
`get` and `auth-service`, and load-tests them with k6. Kubernetes files are in [`k8s/`](k8s/),
setup scripts in [`scripts/`](scripts/). To practise on Docker Desktop first, see
[k8s/README-hpa.md](k8s/README-hpa.md).

### Architecture (cloud)

![Project 2 architecture on EKS](docs/architecture-p2.png)

`get` and `auth-service` (green) are scaled by the HPA between 1 and 5 Pods. Only the two web apps are
reachable from outside, through the AWS load balancer and Traefik; MySQL and MongoDB keep their data on
EBS volumes. Source: [`docs/architecture-p2.dot`](docs/architecture-p2.dot)
(regenerate with `dot -Tpng docs/architecture-p2.dot -o docs/architecture-p2.png`).

### Project 2 prerequisites

- An AWS account, with the AWS CLI logged in (`aws configure`)
- `eksctl`, `kubectl`, `helm` and `k6` installed
- On Windows, run the commands below in **Git Bash** (the scripts are bash)
- A filled-in `.env` (step 2 of the Quick start above); the scripts turn it into Kubernetes Secrets

### Deploy from scratch

Run from the repository root, in this order:

```bash
# 1. Cluster (about 15-20 min) and the default disk type for the database volumes
eksctl create cluster -f k8s/cloud/eks-cluster.yaml
kubectl apply -f k8s/cloud/storageclass-gp3.yaml

# 2. Secrets, MySQL, MongoDB and the Enter Data app (post)
bash scripts/k8s-db-setup.sh --with-post

# 3. auth-service and the NetworkPolicies
bash scripts/k8s-auth-setup.sh

# 4. Show Results app, analytics worker and the autoscalers
kubectl apply -f k8s/get.yaml -f k8s/analytics.yaml -f k8s/hpa.yaml

# 5. Public entry point (Traefik + Ingress); prints the two links when done
bash scripts/k8s-ingress-setup.sh
```

Step 5 prints `http://enter.<IP>.nip.io` (Enter Data) and `http://results.<IP>.nip.io` (Show Results).
Log in with `AUTH_SEED_USERNAME` / `AUTH_SEED_PASSWORD` from `.env`.

### Check it

```bash
kubectl get pods,svc,pvc        # everything Running / Bound
kubectl get hpa                 # TARGETS shows a % (not <unknown>) once metrics-server is ready
kubectl top pods                # CPU / memory per Pod
```

### Load test (autoscaling demo)

```bash
k6 run -e BASE_URL=http://results.<IP>.nip.io -e PASSWORD=<AUTH_SEED_PASSWORD> scripts/k6-hpa.js
```

Runs about 13 minutes: low demand, then increasing (scale-out), then decreasing (scale-in).
The commands to watch the replicas and capture evidence are in [k8s/README-hpa.md](k8s/README-hpa.md).

### Tear down (do this when finished; the cluster costs about $0.30/h while it runs)

```bash
helm uninstall traefik -n traefik        # removes the AWS load balancer first, so the cluster delete is not blocked
eksctl delete cluster -f k8s/cloud/eks-cluster.yaml --wait
```

Deleting the cluster also deletes the database volumes (their data is gone).

## Running the tests

Each Node service has unit tests that need no running containers. Run them in Docker
(no local Node install needed), from the repository root:

```powershell
# Windows PowerShell
docker run --rm -v "${PWD}/auth:/app" -w /app node:24-alpine sh -c "npm ci && npm test"
docker run --rm -v "${PWD}/get:/app"  -w /app node:24-alpine sh -c "npm ci && npm test"
```

```sh
# macOS / Linux
docker run --rm -v "$PWD/auth:/app" -w /app node:24-alpine sh -c "npm ci && npm test"
docker run --rm -v "$PWD/get:/app"  -w /app node:24-alpine sh -c "npm ci && npm test"
```

## Service documentation

- [auth/README.md](auth/README.md): auth-service endpoints, environment variables, security choices
- [get/README.md](get/README.md): show-results-app endpoints, environment variables, security choices
- [post/README.md](post/README.md): enter-data app
- [analytics/README.md](analytics/README.md): analytics-service, document format, reliability
