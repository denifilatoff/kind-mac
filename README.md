# Local kind Kubernetes cluster

> **macOS only.** This setup is tested and supported on macOS exclusively.

## TL;DR

A script-driven local Kubernetes cluster for development on macOS. One command gives you:

- **kind** cluster (1 control-plane + 2 workers, or a single control-plane node with `SINGLE_NODE=true`) — always
- **persistent storage** backed by a host directory — always
- **Istio** service mesh + single ingress gateway on ports 80/443 (HTTPRoute, classic Ingress, Istio Gateway+VirtualService) — optional, `ENABLE_INGRESS`
- **cert-manager** with a self-signed CA (automatic TLS for `*.localhost.localdomain`) — part of ingress
- **local Docker registry** on `localhost:5001` (no `kind load` needed) — optional, `ENABLE_REGISTRY`

## Working in this repo

`./setup.sh` is the single entry point. It is idempotent: the same command
creates a new cluster or upgrades an existing one. `./smoke-test.sh` verifies a
running cluster, and `./kbuild` builds an image and pushes it to the local registry.

Confirm these with the user before running `setup.sh`:

- **Ingress.** `ENABLE_INGRESS` (default `true`) installs Istio and cert-manager
  and binds host ports 80/443. Turn it off for a bare cluster — then nothing
  binds 80/443.
- **Topology.** `SINGLE_NODE` (default `false`) gives 1 control-plane and 2
  workers. Set it to `true` for a lighter control-plane-only cluster.
- **Free ports.** With ingress on, host ports 80/443 must be free — another kind
  cluster or a local web server can hold them. `setup.sh` checks first and exits
  naming the holder; override with `ISTIO_HTTP_PORT` / `ISTIO_HTTPS_PORT`. The
  ports listen on `127.0.0.1` only (`ISTIO_LISTEN_ADDRESS`), so the cluster's
  services are not reachable from other machines; set `0.0.0.0` to publish them
  on every interface. A change takes effect with `--recreate`.
- **One-time host setup.** DNS and the storage directory must exist (see
  [One-time setup](#one-time-setup)). `setup.sh` checks both and exits with the
  fix if either is missing.

Settings live in `.env` (copy from `.env.example`), or in the file `ENV_FILE`
names (see [Several clusters from one checkout](#several-clusters-from-one-checkout)).
`setup.sh` assembles the cluster topology from `kind-config.yaml`
(control-plane), `kind-ports.yaml` (host ports, ingress only), and
`kind-worker.yaml` (each worker). Read those files for the exact node spec.

---

## Quick start

First time only: complete the [one-time host setup](#one-time-setup) (DNS +
storage). Then:

```bash
cp .env.example .env     # adjust if needed
./setup.sh               # create or upgrade the cluster
./smoke-test.sh          # verify
```

Recreate from scratch, optionally wiping persistent storage:

```bash
./setup.sh --recreate [--clean-storage]
```

---

## Architecture

```
macOS host
  *.localhost.localdomain → 127.0.0.1  (dnsmasq)
       │
       └── :80 / :443  ──► kind node NodePort ──► gateway-istio (istio-system)
                            30080 / 30443          ├── HTTPRoute  (Gateway API)
                                                   ├── Ingress    (ingressClassName: istio)
                                                   └── Gateway + VirtualService (Istio native)

  localhost:5001  ──► kind-registry container ──► all kind nodes (containerd mirror)
```

| Entry point                     | Host port    | Used for                                   |
|---------------------------------|--------------|--------------------------------------------|
| `gateway-istio` (istio-system)  | 80 / **443** | `HTTPRoute` · `Ingress` · `VirtualService` |
| Local registry                  | 5001         | Push images, pods pull automatically       |
| Storage                         | —            | `/var/local-path-provisioner`              |

A single `istio-system/gateway` Gateway accepts HTTPRoutes from **any namespace**
on HTTP (:80) and HTTPS (:443). TLS is terminated using the wildcard cert
`istio-system/istio-gw-tls` (issued by `local-ca-issuer`).

Classic `Ingress` resources (`ingressClassName: istio`) and Istio-native
`Gateway`+`VirtualService` are also served by the same `gateway-istio` pod
(configured via `meshConfig.ingressService=gateway-istio` in Istiod).

---

## Prerequisites

Install required tools via Homebrew:

```bash
brew install kind kubectl helm docker
```

Start Docker Desktop (or any Docker-compatible runtime) before running `setup.sh`.

> **istioctl** is downloaded automatically by `setup.sh` if not found in `PATH`.
> To install manually: `curl -sSL https://istio.io/downloadIstio | sh -`

---

## One-time setup

### DNS — wildcard `*.localhost.localdomain`

macOS does not support wildcard entries in `/etc/hosts`. Instead, we use two
components working together:

**dnsmasq** — a lightweight DNS server that runs locally and resolves any
hostname matching `*.localhost.localdomain` to `127.0.0.1`. It is installed via
Homebrew and runs as a user-space service on `127.0.0.1:53`.

**`/etc/resolver/`** — a macOS-specific directory where each file name is a DNS
suffix and its content points to a nameserver for that suffix. By creating
`/etc/resolver/localhost.localdomain` with `nameserver 127.0.0.1`, macOS routes
all `*.localhost.localdomain` lookups to dnsmasq instead of the system DNS.

> `dig` bypasses `/etc/resolver` on macOS. Use `dscacheutil` or `ping` to test.

```bash
# Install and configure dnsmasq
brew install dnsmasq
echo 'address=/.localhost.localdomain/127.0.0.1' >> $(brew --prefix)/etc/dnsmasq.conf
sudo brew services start dnsmasq

# Point macOS resolver for the .localhost.localdomain suffix to dnsmasq
sudo mkdir -p /etc/resolver
echo 'nameserver 127.0.0.1' | sudo tee /etc/resolver/localhost.localdomain

# Flush DNS cache and reload mDNSResponder
sudo dscacheutil -flushcache && sudo killall -HUP mDNSResponder

# Verify (should return 127.0.0.1)
dscacheutil -q host -a name anything.localhost.localdomain
```

If dnsmasq stops after a reboot:

```bash
sudo brew services restart dnsmasq
```

### Host storage

The local-path-provisioner stores PVC data on the host. Create the directory once:

```bash
sudo mkdir -p /var/local-path-provisioner
sudo chmod 777 /var/local-path-provisioner
```

Data here **survives cluster deletion** as long as you don't remove the directory.

---

## Configuration

Copy `.env.example` to `.env` and adjust as needed:

```bash
cp .env.example .env
```

Key options (all have sensible defaults):

```bash
CLUSTER_NAME=local-dev
K8S_VERSION=v1.35.0
ISTIO_VERSION=1.23.3
CERT_MANAGER_VERSION=v1.16.2
MONITORING_CRDS_VERSION=v0.88.1   # qubership-monitoring-operator release of the ServiceMonitor CRD
STORAGE_ROOT=/var/local-path-provisioner
LOCAL_REGISTRY_PORT=5001

# Docker Hub mirrors — tried in order, original registry used as fallback.
# Edit freely; re-run ./setup.sh to apply (no --recreate needed).
MIRRORS=(
  "https://dockerhub.timeweb.cloud"
  "https://dockerhub1.beget.com"
  "https://mirror.gcr.io"
)

# Feature toggles — set to "false" to skip a whole block of components
ENABLE_INGRESS=true    # cert-manager + Gateway API + Istio + IngressClass + wildcard TLS + ServiceMonitor CRD + DNS check
ENABLE_REGISTRY=true   # local kind-registry + Docker Hub mirrors + containerd no-proxy

# Cluster topology
SINGLE_NODE=false      # true → control-plane only (no workers)

# Ingress host ports — bound only when ENABLE_INGRESS=true.
# Change these to run a second cluster alongside one that already holds 80/443.
ISTIO_LISTEN_ADDRESS=127.0.0.1   # 0.0.0.0 publishes the ports on every interface
ISTIO_HTTP_PORT=80
ISTIO_HTTPS_PORT=443
```

Precedence: **env var > env file > in-script default**. So you can pin a flag in
`.env` and still override it for a one-off run via the command line. The env
file is `.env` next to the scripts, unless `ENV_FILE` names another one. Every
setting above except `MIRRORS` can be overridden this way; `MIRRORS` is an array
and is set only in the env file.

### Several clusters from one checkout

Give each cluster its own env file and point `ENV_FILE` at it. `.env` stays as
it is, and both `setup.sh` and `smoke-test.sh` read the file `ENV_FILE` names:

```bash
cp .env.example ~/clusters/other.env   # set CLUSTER_NAME and the rest there
ENV_FILE=~/clusters/other.env ./setup.sh
ENV_FILE=~/clusters/other.env ./smoke-test.sh
```

A relative `ENV_FILE` is resolved against the current directory. If the file
does not exist, both scripts stop with
`ENV_FILE=<path> does not exist. Point ENV_FILE at an existing file, ...`.
Env files named `.env.*` inside the checkout are ignored by git, except
`.env.example`.

Give each cluster its own values for the settings that clusters share:

- `STORAGE_ROOT`: `./setup.sh --recreate --clean-storage` wipes everything under
  it, so a shared directory loses the other cluster's volumes too.
- `ISTIO_HTTP_PORT` / `ISTIO_HTTPS_PORT`, with ingress on: only one cluster can
  hold a port (see [Custom cluster name](#custom-cluster-name)). `smoke-test.sh`
  sends its requests to the ports the env file sets.

---

## Running the cluster

```bash
# Create cluster + install/upgrade all components (idempotent)
./setup.sh

# Delete and recreate from scratch (keeps host storage)
./setup.sh --recreate
```

### Custom cluster name

By default the cluster is named `local-dev` (from `.env.example`). To create
a cluster with a different name, override `CLUSTER_NAME` — either edit `.env`
or pass it inline for a one-off run:

```bash
# Option 1: edit .env permanently
echo 'CLUSTER_NAME=my-cluster' >> .env
./setup.sh

# Option 2: inline override (does not modify .env)
CLUSTER_NAME=my-cluster ./setup.sh

# Switch kubectl context to the new cluster
kubectl config use-context kind-my-cluster

# Tear it down later (must pass the same name)
kind delete cluster --name my-cluster
```

> **Host ports 80/443.** kind binds them only when `ENABLE_INGRESS=true`, so a
> bare cluster (`ENABLE_INGRESS=false`) never conflicts and can run alongside
> any other. With ingress on, only one cluster can hold 80/443 at a time:
> `setup.sh` checks the ports first and exits naming the holder if they are
> taken. Give each ingress-enabled cluster its own `ISTIO_HTTP_PORT` /
> `ISTIO_HTTPS_PORT` to run several at once.

### Single-node cluster

By default the cluster has 1 control-plane node and 2 worker nodes. Set
`SINGLE_NODE=true` to run a control-plane-only cluster — kind leaves that node
schedulable, so every workload lands on it. This uses less memory and starts
faster, at the cost of not exercising multi-node scheduling.

```bash
# One-off single-node cluster
SINGLE_NODE=true ./setup.sh --recreate

# Or pin it in .env
echo 'SINGLE_NODE=true' >> .env
./setup.sh --recreate
```

### Optional features

Two large blocks of `setup.sh` can be skipped via flags. Persistent storage
and the kind cluster itself are always created.

| Flag | Default | What it controls |
|------|---------|------------------|
| `ENABLE_INGRESS` | `true` | DNS-wildcard check, `istioctl` auto-download, cert-manager + self-signed CA, Gateway API CRDs, Istio control plane, `IngressClass istio`, shared `Gateway`, wildcard TLS secret, RBAC for `gateway-istio`, NodePort patch, ServiceMonitor CRD |
| `ENABLE_REGISTRY` | `true` | `kind-registry` container + KEP-1755 ConfigMap, Docker Hub mirrors, containerd no-proxy override, `localhost:5001` → `kind-registry:5000` redirect |

```bash
# Skip the whole ingress stack — leaves a bare cluster + storage + local registry
ENABLE_INGRESS=false ./setup.sh --recreate

# Skip the local registry block — leaves a bare cluster + storage + ingress
ENABLE_REGISTRY=false ./setup.sh --recreate

# Both off — minimal cluster: just kind nodes + local-path-provisioner
ENABLE_INGRESS=false ENABLE_REGISTRY=false ./setup.sh --recreate
```

The smoke test assumes ingress is on; with `ENABLE_INGRESS=false` it will
fail on the HTTPRoute and Istio-sidecar checks.

---

## Smoke test

Verifies all cluster components are working correctly:

```bash
./smoke-test.sh
```

Checks: DNS resolution, Istio HTTP/HTTPS ingress (Gateway API + classic Ingress),
PVC provisioning, and Istio sidecar injection.

Creates a temporary `smoke-test` namespace, runs the tests, and deletes the namespace
on success. On failure it leaves resources in place for investigation.

---

## Usage

### Kubernetes Gateway API with HTTPRoute (recommended)

`setup.sh` creates a shared `Gateway` in `istio-system` backed by the
`gateway-istio` pod on ports 80/443. HTTPRoutes from any namespace attach to
it via `parentRefs`.

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: my-app
  namespace: my-namespace
spec:
  parentRefs:
    - name: gateway
      namespace: istio-system
  hostnames:
    - my-app.localhost.localdomain
  rules:
    - backendRefs:
        - name: my-app-svc
          port: 80
```

Access: `https://my-app.localhost.localdomain` (HTTPS terminated at the Gateway
using the wildcard cert `istio-system/istio-gw-tls`).

---

### Classic Ingress with automatic TLS

Use `ingressClassName: istio` instead of `nginx`. For HTTPS, reference the
shared wildcard secret `istio-gw-tls` (in `istio-system`) in the `tls:` block —
Istio reads it from there and terminates TLS for the matching hostname.

```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: my-app
spec:
  ingressClassName: istio
  tls:
    - hosts: [my-app.localhost.localdomain]
      secretName: istio-gw-tls   # shared wildcard cert in istio-system
  rules:
    - host: my-app.localhost.localdomain
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: my-app-svc
                port:
                  number: 80
```

Access: `https://my-app.localhost.localdomain`

---

### Istio Gateway + VirtualService (Istio native)

`setup.sh` provisions a wildcard TLS certificate (`istio-system/istio-gw-tls`) shared
by all Gateways via `credentialName`.

```yaml
apiVersion: networking.istio.io/v1alpha3
kind: Gateway
metadata:
  name: my-gateway
spec:
  selector:
    istio: ingressgateway
  servers:
    - port:
        number: 80
        name: http
        protocol: HTTP
      hosts: [my-app.localhost.localdomain]
    - port:
        number: 443
        name: https
        protocol: HTTPS
      tls:
        mode: SIMPLE
        credentialName: istio-gw-tls   # shared wildcard cert from setup.sh
      hosts: [my-app.localhost.localdomain]
---
apiVersion: networking.istio.io/v1alpha3
kind: VirtualService
metadata:
  name: my-app
spec:
  hosts: [my-app.localhost.localdomain]
  gateways: [my-gateway]
  http:
    - route:
        - destination:
            host: my-app-svc
            port:
              number: 80
```

Access:
- HTTP:  `http://my-app.localhost.localdomain`
- HTTPS: `https://my-app.localhost.localdomain`

> **Per-service TLS**: create a `Certificate` in `istio-system` with your desired
> `secretName` and reference it as `credentialName` in the Gateway.

---

### Persistent Volume Claim

```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: my-data
spec:
  accessModes: [ReadWriteOnce]
  storageClassName: local-path   # default — can be omitted
  resources:
    requests:
      storage: 5Gi
```

---

### Local Docker registry

`setup.sh` starts a `registry:2` container (`kind-registry`) connected to the kind
Docker network. Containerd on every node redirects `localhost:5001` →
`http://kind-registry:5000`, so pod specs use `image: localhost:5001/<name>:<tag>`
and the image is pulled from the local registry automatically.

**Build and push in one step** with `kbuild`:

```bash
./kbuild my-service:latest .
./kbuild my-service:latest --build-arg ENV=dev .
./kbuild my-service:latest --file ./docker/Dockerfile .
```

Reference in pod spec:

```yaml
spec:
  containers:
    - name: my-service
      image: localhost:5001/my-service:latest
      imagePullPolicy: Always   # re-pull on every pod restart
```

> Use `imagePullPolicy: Always` with mutable tags like `latest` so
> `kubectl rollout restart` always picks up the freshly pushed image.

Inspect registry contents:

```bash
curl -s http://localhost:5001/v2/_catalog | jq
curl -s http://localhost:5001/v2/my-service/tags/list | jq
```

---

## Trust the self-signed CA in your browser

```bash
# Export the CA certificate
kubectl get secret local-ca-secret -n cert-manager \
  -o jsonpath='{.data.tls\.crt}' | base64 -d > local-ca.crt

# Add to macOS system keychain and trust it
sudo security add-trusted-cert -d -r trustRoot \
  -k /Library/Keychains/System.keychain local-ca.crt

# Restart your browser
```

---

## Tear down

```bash
# Use the cluster name from your env file (default: local-dev)
kind delete cluster --name local-dev

# Optional — removes all persistent data
sudo rm -rf /var/local-path-provisioner
```

---

## Registry mirrors / Docker Hub proxy

`setup.sh` writes containerd `hosts.toml` files directly into each node and
restarts containerd — no cluster recreation required. Edit the `MIRRORS` array
in `.env` (see [Configuration](#configuration)) and re-run:

```bash
./setup.sh   # idempotent — reconfigures mirrors on the running cluster
```

Mirrors are tried in order; the original registry is used as a fallback.

To verify mirrors are active on a running node:

```bash
docker exec ${CLUSTER_NAME}-control-plane \
  cat /etc/containerd/certs.d/docker.io/hosts.toml
```

---


## Troubleshooting

| Problem | Fix |
|---------|-----|
| Port 80/443 already in use (ingress on) | Free the holder (`sudo lsof -nP -iTCP:80 -sTCP:LISTEN`), or set `ISTIO_HTTP_PORT` / `ISTIO_HTTPS_PORT` in the env file (`.env`, or the file `ENV_FILE` names). A bare cluster (`ENABLE_INGRESS=false`) does not bind these ports. |
| DNS not resolving | Check dnsmasq is running: `sudo brew services list \| grep dnsmasq`; flush cache: `sudo dscacheutil -flushcache && sudo killall -HUP mDNSResponder` |
| Ingress not routing | Confirm `ingressClassName: istio` is set (not `nginx`) |
| Istio pods pending | Ensure Docker Desktop has ≥ 4 CPU / 8 GB RAM allocated |
| TLS cert not issued | `kubectl describe certificaterequest -A` and check cert-manager logs |
| ImagePullBackOff (public image) | Edit `MIRRORS` in `.env`, re-run `./setup.sh` (no `--recreate` needed) |
| ImagePullBackOff (local image) | `./kbuild <image>:<tag> <context>`; use `localhost:5001/…` in pod spec |
| smoke-test DNS check fails | Verify `/etc/resolver/localhost.localdomain` exists and dnsmasq is running |
