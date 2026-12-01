# ShopLite

A tiny online shop split into five containers. The application is deliberately
minimal; the real work in this project is the Docker / AWS / CI side.

| Service   | Folder               | Stack                  | Port | Table      | Endpoints                                                     |
|-----------|----------------------|------------------------|------|------------|---------------------------------------------------------------|
| frontend  | `frontend/`          | React (Vite)           | 80   | –          | UI; calls `/api/<service>/...`                                |
| catalog   | `catalog-service/`   | Node.js + Express      | 3000 | `products` | `GET /health`, `GET /products`, `GET /products/:id`, `POST /products` |
| inventory | `inventory-service/` | Go, `net/http`         | 8081 | `stock`    | `GET /health`, `GET /stock/:productId`, `POST /stock/reserve` |
| orders    | `order-service/`     | Java 21, Spring Boot   | 8082 | `orders`   | `GET /health`, `GET /orders`, `POST /orders`                  |
| postgres  | –                    | `postgres:17-alpine`   | 5432 | all three  | –                                                             |

`POST /orders {"productId":1,"quantity":2}` → orders asks catalog for the price
(unknown product → `400`), asks inventory to reserve stock (not enough → `409`),
then saves the order with `total = price × quantity` and returns `201`.

![ShopLite storefront deployed on Kubernetes](docs/screenshots/shoplite-ui.png)

## Configuration

Every value comes from the environment; see [`.env.example`](.env.example).
Copy it to `.env` (git-ignored) and set real values.

## Running without Docker (for app development only)

Needs Postgres, Node 22+, Go 1.26, Java 21 + Maven.

```bash
# 1. database
createdb shopdb && psql -d shopdb -f db/init.sql

# 2. backends (each in its own terminal, with DB_* exported)
cd catalog-service && npm install && npm start            # :3000
cd inventory-service && go run .                           # :8081
cd order-service && mvn spring-boot:run                    # :8082

# 3. frontend: Vite proxies /api/* to the backends like nginx will
cd frontend && npm install && npm run dev                  # :5173
```

The inventory binary also supports `inventory-service -healthcheck`, which
calls its own `/health` and exits 0/1, for use in a distroless `HEALTHCHECK`.

## Local Kubernetes (Minikube)

The `k8s/` directory deploys the same five containers to a local Minikube
cluster in the `shoplite` namespace. It uses only native Kubernetes resources
(no Helm, no Compose):

| Resource | Purpose |
|----------|---------|
| namespace `shoplite` | Isolates this deployment from anything else in the cluster. |
| StatefulSet `postgres` + PVC `postgres-data` | Single-replica PostgreSQL with stable storage. The PVC is standalone, so deleting the StatefulSet does **not** delete the data. |
| Deployments `catalog`, `inventory`, `orders` + ClusterIP Services | Backends, reachable only inside the cluster. |
| Deployment `frontend` + NodePort Service | The only publicly exposed workload (port `30080`). Nginx proxies `/api/catalog`, `/api/inventory`, `/api/orders` to the backends. |
| ConfigMaps | Non-secret settings, schema/seed SQL, and the Kubernetes-specific Nginx config. |
| Secret `shoplite-db` | Database password. Generated locally, git-ignored, never committed. |

### Prerequisites

- Docker Desktop (or another Docker daemon) running.
- `minikube`, `kubectl` and `bash` on `PATH`.
- A running cluster started with the Docker driver:

  ```bash
  minikube start --driver=docker
  kubectl config current-context   # must print "minikube"
  ```

### 1. Build and load the images

The manifests use locally built images named `shoplite-*:local` with
`imagePullPolicy: IfNotPresent`. Minikube cannot see Docker Desktop's image
store, so every image must be loaded into the cluster:

```bash
docker build -t shoplite-catalog:local   ./catalog-service
docker build -t shoplite-inventory:local ./inventory-service
docker build -t shoplite-orders:local    ./order-service
docker build -t shoplite-frontend:local  ./frontend

minikube image load shoplite-catalog:local
minikube image load shoplite-inventory:local
minikube image load shoplite-orders:local
minikube image load shoplite-frontend:local

minikube image ls | grep shoplite   # confirm all four are present
```

### 2. Create the database Secret

The Secret is intentionally not in Git. This script creates the namespace if
needed, generates a random hex password, writes
`k8s/database/secret.yaml` (mode `600`, git-ignored) and applies it:

```bash
bash scripts/k8s-secret.sh
```

It refuses to rotate the password while the `postgres-data` PVC exists,
because PostgreSQL only reads `POSTGRES_PASSWORD` on first initialisation.

### 3. Deploy

```bash
kubectl apply -k k8s/
```

Wait for the database first, then for the application:

```bash
kubectl -n shoplite rollout status statefulset/postgres --timeout=180s
kubectl -n shoplite rollout status deployment/catalog --timeout=120s
kubectl -n shoplite rollout status deployment/inventory --timeout=120s
kubectl -n shoplite rollout status deployment/orders --timeout=180s
kubectl -n shoplite rollout status deployment/frontend --timeout=120s
```

Or watch everything settle:

```bash
kubectl -n shoplite get pods -w
kubectl -n shoplite get pvc,svc
```

Expected: `postgres-0` is `Running` and its PVC is `Bound`; the four
Deployments each have one `1/1 Running` Pod; only the `frontend` Service is
`NodePort`, the rest are `ClusterIP`.

### 4. Open the shop

The Docker-driver node IP is usually not routable from the host, so use
Minikube's tunnel (keep this terminal open):

```bash
minikube service frontend -n shoplite --url
```

Alternatively, port-forward the Service:

```bash
kubectl -n shoplite port-forward svc/frontend 8088:80
# then open http://127.0.0.1:8088
```

### 5. Verify

```bash
# Frontend and backend health through the public Nginx path
curl http://127.0.0.1:8088/healthz
curl http://127.0.0.1:8088/api/catalog/health
curl http://127.0.0.1:8088/api/inventory/health
curl http://127.0.0.1:8088/api/orders/health

# Full order flow (creates an order and decrements stock)
bash scripts/k8s-e2e.sh http://127.0.0.1:8088

# 409 (not enough stock) and 400 (unknown product); leaves data unchanged
bash scripts/k8s-negative-tests.sh http://127.0.0.1:8088
```

`scripts/k8s-e2e.sh` changes data on every run: it creates an order and
reserves stock. The default is one Keyboard order (product `1`, quantity `2`).

### Update a service

Rebuild the image, reload it, and restart the Deployment. Reloading an image
with the same tag is not enough on its own, because existing Pods keep the
image they started with:

```bash
docker build -t shoplite-catalog:local ./catalog-service
minikube image load shoplite-catalog:local
kubectl -n shoplite rollout restart deployment/catalog
kubectl -n shoplite rollout status deployment/catalog
```

### Roll back a Deployment

```bash
kubectl -n shoplite rollout history deployment/catalog
kubectl -n shoplite rollout undo deployment/catalog
kubectl -n shoplite rollout status deployment/catalog
```

### Troubleshooting

| Symptom | Likely cause and fix |
|---------|----------------------|
| `ErrImageNeverPull` / `ImagePullBackOff` | The image is not inside Minikube, or the name/tag does not match. Re-run `docker build` and `minikube image load`, then `kubectl rollout restart`. |
| `CrashLoopBackOff` | Check `kubectl -n shoplite logs deploy/<name> --previous` and `kubectl -n shoplite describe pod <pod>`. |
| `Pending` Pod | Not enough CPU/memory, or the PVC is not `Bound`. Check `kubectl -n shoplite describe pod <pod>` and `kubectl -n shoplite get pvc`. |
| PVC stuck `Pending` | Confirm a default StorageClass exists: `kubectl get storageclass`. Minikube's `standard` class is used implicitly. |
| Catalog/orders return `503` from `/health` | PostgreSQL is not ready yet. Check `kubectl -n shoplite logs postgres-0` and wait for `pg_isready`. |
| Nginx returns `502`/`503` with `{"error":"backend service unavailable"}` | A backend Service has no ready endpoints. Check `kubectl -n shoplite get endpoints` and the backend Pods. |
| Frontend loads but API calls fail | Inspect the Nginx config in the `frontend-nginx` ConfigMap. The ConfigMap is mounted with `subPath`, so restart the Deployment after editing it. |
| `postgres-0` restarts or is deleted | Data is on the PVC and survives. The backends briefly log connection errors and recover; catalog handles the dropped idle connection without exiting. |
| `minikube service` URL does not open | The command keeps a tunnel open; leave it running. Otherwise use `kubectl port-forward svc/frontend 8088:80`. |

The frontend image runs Nginx as root to bind port `80`; this keeps the existing
Docker/AWS image compatible. Hardening it would mean switching to an
unprivileged Nginx image and a high port. Ingress is not used because the
Minikube `ingress` addon is disabled; the NodePort is the public entry point.

#### Rebuilding an image when `minikube image load` cannot reach Docker

If `minikube image load` fails with `Cannot connect to the Docker daemon`, the stored
profile metadata is out of sync with the node (it reports Docker while the node runs
containerd). Save the image, copy the tarball into the node, and import it directly:

```bash
docker save shoplite-frontend:local -o frontend.tar
docker cp frontend.tar minikube:/home/docker/frontend.tar
minikube ssh -- 'sudo ctr -n k8s.io images rm docker.io/library/shoplite-frontend:local'
minikube ssh -- 'sudo ctr -n k8s.io images import /home/docker/frontend.tar'
minikube ssh -- 'rm -f /home/docker/frontend.tar'
kubectl -n shoplite rollout restart deployment/frontend
```

Use the same steps for `shoplite-catalog:local`, `shoplite-inventory:local` or
`shoplite-orders:local`. `minikube image ls` can look empty even when the image is
present; check the node runtime with `minikube ssh -- sudo crictl images`.

### Clean up

Stop the workloads but keep the database volume and Secret:

```bash
kubectl -n shoplite delete deployment frontend catalog inventory orders
kubectl -n shoplite delete statefulset postgres
kubectl -n shoplite delete service --all
# Re-deploy later with: kubectl apply -k k8s/
```

Delete the whole deployment, including the PVC and **all database data**:

```bash
kubectl delete -k k8s/
```

> **Warning:** `kubectl delete -k k8s/` includes the namespace, so the PVC and
> every order/product/stock row are deleted with it. The generated
> `k8s/database/secret.yaml` stays on disk (git-ignored).

To remove everything, including the local cluster:

```bash
minikube delete -p minikube
```

## TODO (the actual project)

- [ ] Dockerfiles + `.dockerignore` for each service
- [ ] `frontend/nginx.conf` (template with `SERVER_NAME`, `/api/*` proxying, default `444` server)
- [ ] `scripts/up.sh`, `scripts/down.sh`
- [ ] `scripts/push.sh`, `scripts/deploy.sh`
- [ ] `.github/workflows/ci.yml`, `deploy.yml`
- [ ] `docs/evidence/`
