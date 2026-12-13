# Couchbase log analytics & traces demo

GKE demo that generates scenario-driven structured logs, stores them in Couchbase, and replaces Kibana with **Grafana** dashboards plus **[Couchbase Traces](https://github.com/mminichino/couchbase-traces)** (`v1.3.0`) for log search, distributed traces, metrics, and sessions over Couchbase Search and SQL++.

Pipeline:
- **Synthetic log pipeline:** Java generator → Logstash (TCP) → Kafka → Couchbase sink → `logs.app.events` (`events_fts` Search index + SQL++ / Analytics).
- **OTLP pipeline:** OpenTelemetry Collector (`cbt-otel-collector`) → OTLP Ingest (`cbt-ingest`) → `otel.default.*` (`fts_otel_logs`, `fts_otel_traces`, GSI).
- **Observability & dashboards:** **Couchbase Traces** queries both `logs.app.events` (`App Events` source) and `otel.default.*` (`Logs`, `Traces`, `Metrics`, `Sessions` sources); **Grafana** serves Explore and provisioned operational dashboards over SQL++.

Full design: [`docs/implementation-plan.md`](docs/implementation-plan.md).

## What you get

| Surface | Role |
| --- | --- |
| Couchbase Traces | Log search, trace waterfall, metrics, dashboards, and alerts on Couchbase (`v1.3.0`, HTTPS Ingress) |
| Grafana | Explore + provisioned Logdemo dashboards over SQL++ |
| Generator | Scenario-driven synthetic traffic (`make scenario name=…`) |

TLS uses **browser-trusted certificates from Google Public CA** (cert-manager ACME `ClusterIssuer` `google-public-ca`, DNS-01 on Cloud DNS) on the cluster **HAProxy** Ingress (`ingressClassName: haproxy`). One-time setup per cluster: `make tls` (`infra/gke/setup-public-ca.sh`; also run by `make cluster`) before `make up`. Hostnames must be inside your public Cloud DNS zone (`DNS_ZONE`, default `usc1-demo-gcp-unix-us-com`). Plan and rollback: `docs/google-public-ca-tls-plan.md`. Point Couchbase Traces, Grafana, and Couchbase UI DNS A records at the HAProxy LoadBalancer IP (`make url` prints the live values for your cluster).

Default Kubernetes namespace: `logdemo` (overridable via `NAMESPACE`).

## Quick start

Prerequisites: `gcloud`, `kubectl`, `helm`, Docker buildx, Maven (Java 21), a GKE cluster from your Terraform config (with cert-manager and HAProxy Ingress available), and Artifact Registry / Secret Manager access.

```bash
cp .env.example .env   # set TF_DIR, CLUSTER_NAME, TRACES_HOST, GRAFANA_HOST, COUCHBASE_UI_HOST
# Cluster already exists? SKIP_TF=1 in .env or on the command line.
make cluster SKIP_TF=1

# Build Connect, generator, and Grafana images (Couchbase Traces pulls directly from public ghcr.io/mminichino)
make images

# Operators → platform → apps → couchbase-traces
make up

make status
make url
```

`.env` is gitignored; keep live hostnames and paths only there (or pass `TRACES_HOST` / `GRAFANA_HOST` / `COUCHBASE_UI_HOST` on the command line). Do not put them in committed files — this repo is public. Point all three DNS A records at the HAProxy LoadBalancer IP from `make url`.

First sign-in & passwords:
- **Couchbase Traces (`https://<traces.host>`):** On first visit to a fresh cluster, register the initial team admin account at `/register`. Team creation automatically seeds the `Couchbase` connection and five default sources (`App Events` on `logs.app.events`, plus `Logs`, `Traces`, `Metrics`, and `Sessions` on `otel.default.*`).
- **Grafana (`https://<grafana.host>`):** Sign in as `admin` with the password from Secret Manager:

```bash
gcloud secrets versions access latest --secret=logdemo-grafana-admin-password
gcloud secrets versions access latest --secret=logdemo-cb-analyst-password
```

### Run the demo

Presenter steps (sign-in, dashboards, inject `payment-outage`, Couchbase Traces search/trace): [`docs/demo-script.md`](docs/demo-script.md).

```bash
make scenario name=payment-outage
```

Port-forward the generator with `make ui`. Couchbase Traces, Grafana, and the Couchbase Web Console are public HTTPS when their hosts are set — use `make url`. Sign into the Couchbase console as **`demo-analyst`**, not Administrator.

Teardown releases: `make down`. Full destroy (releases, Ingress, IP release, terraform destroy): `make destroy`.

## Layout

| Path | Role |
| --- | --- |
| `charts/00-operators` | Strimzi, Couchbase Autonomous Operator, External Secrets |
| `charts/10-platform` | Kafka, Connect, Couchbase cluster (`logs`, `otel`, `cbt_meta`), RBAC users, init Job, ExternalSecrets |
| `charts/20-apps` | Logstash, generator, sink connector, Grafana, cert-manager Certificates (Google Public CA), HAProxy Ingresses |
| `charts/30-couchbase-traces` | Couchbase Traces `v1.3.0` (`cbt-setup` hook Job, `cbt-ingest`, `cbt-otel-collector`, `cbt-app`, Certificate, HAProxy Ingress) |
| `infra/gke/` | Registry, optional reserved IPs, GSM secrets, IAM |
| `generator/` | Java 21 Spring Boot simulator (Jib) |
| `images/` | `kafka-connect-couchbase`, `grafana-couchbase` |
| `dashboards/` | Grafana dashboard JSON |
| `docs/` | Implementation plan, search cookbook, Grafana sketches |

## Secrets

Twelve Google Secret Manager names (values never in the repo). Created by `infra/gke/create-secrets.sh`. Synced by External Secrets via ClusterSecretStore `gcsm-store` (or your chart-configured store).

| Secret Manager | Kubernetes Secret |
| --- | --- |
| `logdemo-cb-admin-password` | `cb-logdemo-auth` |
| `logdemo-cb-sink-password` | `cb-user-kafka-sink` |
| `logdemo-cb-grafana-password` | `cb-user-grafana-ro` |
| `logdemo-cb-analyst-password` | `cb-user-demo-analyst` |
| `logdemo-cb-cbt-meta-password` | `cb-user-cbt-meta` |
| `logdemo-cb-cbt-query-password` | `cb-user-cbt-query` |
| `logdemo-cb-cbt-ingest-password` | `cb-user-cbt-ingest` |
| `logdemo-cbt-ingest-token` | `cbt-ingest-token` |
| `logdemo-cbt-api-key` | `cbt-api-key` |
| `logdemo-cbt-session-secret` | `cbt-session-secret` |
| `logdemo-cbt-master-key` | `cbt-master-key` |
| `logdemo-grafana-admin-password` | `grafana-admin` |

## Useful docs

- [`docs/demo-script.md`](docs/demo-script.md) — live presenter walkthrough
- [`docs/implementation-plan.md`](docs/implementation-plan.md) — end-state architecture & specifications
- [`docs/search-cookbook.md`](docs/search-cookbook.md) — Couchbase Traces / Search / SQL++ queries
- [`docs/grafana-query-sketches.md`](docs/grafana-query-sketches.md) — working Explore SQL++ sketches
