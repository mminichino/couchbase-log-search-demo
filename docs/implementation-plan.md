# Couchbase log analytics & traces demo: implementation plan

This document is the end-state specification for the demo. Keep this file, `README.md`, and `.cursor/rules/couchbase-log-search-demo.mdc` aligned whenever the design changes.

## Decisions

The demo runs on GKE, generates logs with a scenario-driven Java simulator, and replaces Kibana with two things: **Grafana** for SQL++ operational dashboards and Explore, and **[Couchbase Traces](https://github.com/mminichino/couchbase-traces)** (`v1.3.0`) for ad hoc log search, distributed traces, metrics, sessions, dashboards, and alerts on Couchbase Search and SQL++.

- **Kubernetes: yes, on GKE Standard.** The cluster comes from the existing Terraform config pointed at by `TF_DIR`. The Couchbase Autonomous Operator deploys and manages the cluster, buckets, and users. Strimzi runs Kafka. One `make up` reproduces the stack from a single GitHub repo.
- **Synthetic logs: simulate a system, not random lines.** A seeded simulator models five services handling user requests. Each request emits a correlated chain of structured JSON events through a real logging stack (SLF4J, Logback, logstash-logback-encoder). Injectable incident scenarios give the dashboards a story, and a backfill mode writes 48 hours of history so charts are full when the demo starts.
- **Dashboards: Grafana OSS with the Couchbase data source plugin.** Grafana fits live operational views and Explore-style SQL++. The official plugin is community-supported and unsigned, so the image allows that plugin id. Apache Superset is out of scope.
- **Search & observability UI: Couchbase Traces (`v1.3.0`).** Replaces the earlier custom Next.js Discover MVP. Deployed via dedicated Helm chart `charts/30-couchbase-traces` (`logdemo-traces`) with the full stack: UI/API (`cbt-app`), OTLP ingest (`cbt-ingest`), OpenTelemetry Collector (`cbt-otel-collector`), and a `pre-install,pre-upgrade` schema setup Job (`cbt-setup`). Pre-seeds both the `App Events` source (`logs.app.events` + `events_fts`) and the four OTel sources (`Logs`, `Traces`, `Metrics`, `Sessions` in `otel.default.*`). The Couchbase Web Console and SQL++ `SEARCH()` remain for power users.
- **Access: Couchbase Traces, Grafana, and the Couchbase Web Console are public over HTTPS.** Each has an Ingress on the cluster’s **HAProxy** IngressClass, a cert-manager Certificate issued by the shared `ClusterIssuer` **`google-public-ca`** (Google Public CA via ACME, DNS-01 on Cloud DNS, set up by `infra/gke/setup-public-ca.sh`), and its own hostname (`<traces.host>`, `<grafana.host>`, `<couchbaseUi.host>`). Certificates are browser-trusted (see `docs/google-public-ca-tls-plan.md`; a self-signed fallback exists via `ingress.createSelfSignedIssuer` / `ingress.createIssuer`). Couchbase Traces stores its teams, users, sessions, connections, sources, saved searches, and alerts in `cbt_meta.app.*`. Grafana uses its admin secret from Secret Manager. The console Ingress targets CAO Service `cb-logdemo-ui` with HAProxy cookie persistence on that Service; presenters sign in as **`demo-analyst`**, never Administrator. The generator API stays behind `kubectl port-forward` (`make ui`). Do not enable CAO `exposedFeatures` / LoadBalancer public networking for SDK clients unless explicitly requested. Do not use GCE `ManagedCertificate` for these apps.
- **Secrets: Google Secret Manager.** External Secrets Operator syncs them into the cluster through Workload Identity (`gcsm-store`). No secret value is stored in the repo.

| Layer | Choice | Version to pin | Deployed by |
| --- | --- | --- | --- |
| Platform | GKE Standard in `us-central1`, Workload Identity on | regular release channel | existing Terraform config, applied by `make cluster` |
| Secrets | Google Secret Manager with [External Secrets Operator](https://external-secrets.io/latest/provider/google-secrets-manager) | current chart; `ClusterSecretStore` `gcsm-store` | Helm, in `00-operators` / `10-platform` |
| Log source | Java 21 Spring Boot generator | own image in Artifact Registry | `20-apps` |
| Shipper | Logstash, TCP in, Kafka out | 8.15.x | `20-apps` |
| Stream | Apache Kafka, KRaft, single node | Strimzi default aligned with Kafka 4.3.x | Strimzi operator (`10-platform`) |
| Sink | Kafka Connect with the [Couchbase sink connector](https://docs.couchbase.com/kafka-connector/current/release-notes.html) | 4.3.7 | Strimzi `KafkaConnect` (`10-platform`) + `KafkaConnector` (`20-apps`) |
| Store and search | Couchbase Server Enterprise: data, index, query, search, analytics | 8.0.x | Couchbase Autonomous Operator 2.9.x (`10-platform`) |
| Dashboards | Grafana OSS with [couchbase-datasource](https://www.couchbase.com/blog/grafana-couchbase-plugin-beta-released/) | Grafana 12.4.15, plugin 1.2.1 | custom image in Artifact Registry, `20-apps` |
| Log search & OTel observability | [Couchbase Traces](https://github.com/mminichino/couchbase-traces) (`couchbase-traces`, `couchbase-traces-ingest`, `couchbase-traces-otel-collector`) | 1.3.0 | public images in `ghcr.io/mminichino`, `30-couchbase-traces` |
| External access | HAProxy IngressClass + cert-manager Certificates from Google Public CA (`ClusterIssuer google-public-ca`); HTTP redirected to HTTPS | cert-manager and HAProxy on cluster | `20-apps` and `30-couchbase-traces` |

## Architecture

```text
generator (structured JSON over TCP)
    → Logstash :5000
    → Kafka topic logs.app.v1
    → Kafka Connect couchbase-sink
    → Couchbase logs.app.events (TTL 1d)
         ├─ Search index events_fts + GSI idx_events_ts → Couchbase Traces ("App Events")
         └─ Query / Analytics (+ GSI idx_events_ts_ms_num) → Grafana

OTLP clients / cbt-app
    → cbt-otel-collector (:4317 gRPC / :4318 HTTP, OpAMP → cbt-app:4320)
    → cbt-ingest (:4320)
    → Couchbase otel.default.* (TTL 24h)
         └─ fts_otel_logs / fts_otel_traces + GSI → Couchbase Traces ("Logs", "Traces", "Metrics", "Sessions")

Couchbase cbt_meta.app.* (17 collections) → Couchbase Traces teams, users, sessions, sources, saved searches, alerts
```

## Synthetic log pattern

The simulated system is a fictional shop with five services: `gateway`, `auth`, `catalog`, `orders`, `payments`. One simulated user request becomes 3 to 8 events that share a `trace_id` as the request crosses services.

Design rules for the generator:

1. **Real logging path.** Events are emitted with SLF4J and Logback using `logstash-logback-encoder`, with fields set through MDC and structured arguments.
2. **Event time is simulated.** Every event carries its own `ts` and `ts_ms` from a simulation clock. Logstash and Couchbase never substitute ingest time.
3. **Realistic distributions.** Poisson arrivals, a day and night traffic curve, log-normal latency per endpoint, and a level mix near 88% INFO, 8% WARN, 3% ERROR, 1% DEBUG in normal operation.
4. **Deterministic.** One `seed` value reproduces the same stream.
5. **Scripted incidents.** Named scenarios shift the distributions for a time window (`payment-outage`, `latency-creep`, `auth-attack`, `bad-deploy`).
6. **Two modes.** `backfill` writes 48 hours of history at an average of 5 events per second (~864,000 documents), then switches to `live` at 20 events per second.

| Field | Type | Example |
| --- | --- | --- |
| `event_id` | string, UUID | document key in Couchbase |
| `ts` | string, ISO-8601 UTC | `2026-11-10T14:03:22.418Z` |
| `ts_ms` | number, epoch millis | `1794319402418` |
| `level` | string | `ERROR` |
| `service`, `version`, `env` | string | `payments`, `2.4.1`, `demo` |
| `host`, `region` | string | `payments-7c9d-x2k`, `us-east` |
| `logger`, `thread` | string | `c.d.payments.ChargeService` |
| `message` | string | `Charge declined by upstream` |
| `trace_id`, `span_id` | string | correlates events of one request |
| `http_method`, `http_path`, `http_status` | string, string, number | `POST`, `/api/orders`, `503` |
| `duration_ms` | number | `412` |
| `user_id`, `client_ip` | string | synthetic values only |
| `exception_class`, `stack_trace` | string, present on errors | `java.net.SocketTimeoutException` |
| `scenario` | string, present during incidents | `payment-outage` |

## Couchbase design

The Couchbase Autonomous Operator deploys **three** pods (`couchbase.servers: 3`), each running `data`, `index`, `query`, `search`, and `analytics` (`12Gi` memory limit per pod; cluster quotas `dataMb: 1536`, `indexMb: 6144` MOI, `searchMb: 1024`, `analyticsMb: 1024`).

| Object | Definition | Why |
| --- | --- | --- |
| Bucket `logs` | Magma, 1024 MiB quota, 0 replicas, `scopes.managed: true` | Holds `logs.app.events` (`maxTTL` 24h) |
| Bucket `otel` | Magma, 128 vBuckets, 256 MiB quota, 0 replicas, `scopes.managed: false` | Holds `otel.default.*` collections & TTLs managed by `cbt-setup` |
| Bucket `cbt_meta` (CR `cbt-meta`) | Magma, 128 vBuckets, 256 MiB quota, 0 replicas, `scopes.managed: false` | Holds `cbt_meta.app.*` (17 metadata collections) managed by `cbt-setup` |
| Index `idx_events_ts_ms_num` | `(TO_NUMBER(ts_ms), level, service, region)` on `logs.app.events` | Required for Grafana (`time_range(ts_ms)` → `TO_NUMBER(ts_ms)`) |
| Index `idx_events_ts` | `(ts DESC)` on `logs.app.events` | Supports time-ordered SQL++ scans from Couchbase Traces (`App Events`) |
| Search index `events_fts` | Scoped FTS index under `logs.app` on `message`, `ts`, keywords, and numbers | Powers Lucene search in Couchbase Traces (`App Events`) and SQL++ `SEARCH()` |
| Search indexes `fts_otel_logs`, `fts_otel_traces` | Scoped FTS indexes under `otel.default` (created by `cbt-setup`) | Powers Lucene search on OTel logs and traces |
| Analytics view `logs.app.events_v` | Shadow dataset + typed tabular view | Supports Analytics SQL++ aggregations in Grafana |
| User `kafka-sink` | `data_writer`, `data_reader` on `logs.app.events` | Kafka Connect sink |
| User `grafana-ro` | `query_select`, `fts_searcher`, `query_use_sequential_scans` on `logs.app` + `analytics_reader` | Grafana data source |
| User `cbt-meta` | KV + Query CRUD on `cbt_meta` + `query_system_catalog` | Couchbase Traces metadata store |
| User `cbt-query` | `query_select`, `fts_searcher` on `otel` and `logs.app` + `query_system_catalog` | Couchbase Traces default connection user |
| User `cbt-ingest` | `data_writer`, `data_reader` on `otel` | Couchbase Traces OTLP ingest service |
| User `demo-analyst` | `ro_admin` + read/query/search on `logs` and `otel` | Presenter console / Query Workbench login |

## Dashboards and search

### Grafana (`charts/20-apps`)

- Custom image (`grafana/grafana:12.4.15` + `couchbase-datasource` `1.2.1`) with `GF_PLUGINS_ALLOW_LOADING_UNSIGNED_PLUGINS=couchbase-datasource`.
- Three provisioned dashboards in folder **Logdemo**: **Executive overview**, **Service health**, and **Incident review**.
- Plugin rules: include `time_range(ts_ms)` once in `WHERE`, return RFC3339/string time columns (`MILLIS_TO_STR(...) AS \`time\`` or `TO_STRING(ts_ms)`), and quote `` `level` ``.

### Couchbase Traces (`charts/30-couchbase-traces`)

Deployed directly from public `ghcr.io/mminichino/*:1.3.0` multi-arch images:

| Component | Workload | Ports & role |
| --- | --- | --- |
| `cbt-setup` | Helm `pre-install,pre-upgrade` Job (`couchbase-traces-ingest:1.3.0`) | Runs `node packages/ingest/dist/setup/cli.js` against `couchbase://cb-logdemo` to create `otel.default.*` and `cbt_meta.app.*` collections, GSI + FTS indexes, and `meta::schema` before app/ingest pods start |
| `cbt-ingest` | Deployment + ClusterIP Service (`couchbase-traces-ingest:1.3.0`) | OTLP HTTP ingest on `:4320`, authenticated with `Bearer $CBT_INGEST_TOKEN` (`≥ 32` chars), writing to `otel.default.*` as `cbt-ingest` |
| `cbt-app` | Deployment + ClusterIP Service (`couchbase-traces:1.3.0`) | UI + `/api/*` proxy on `:8080`, Express API on `:8000`, OpAMP server on `:4320`. Pre-seeds connection `Couchbase` (`cbt-query`) and 5 sources (`App Events`, `Logs`, `Traces`, `Metrics`, `Sessions`) via `DEFAULT_CONNECTIONS` and `DEFAULT_SOURCES` |
| `cbt-otel-collector` | Deployment + ClusterIP Service (`couchbase-traces-otel-collector:1.3.0`) | OpAMP-supervised OpenTelemetry Collector (`:4317` gRPC, `:4318` HTTP, `:13133` health, `:8888` metrics) forwarding to `http://cbt-ingest:4320` |
| `traces` Ingress + `traces-tls` Certificate | HAProxy Ingress + cert-manager Certificate (`ClusterIssuer google-public-ca`) | Public HTTPS at `https://<traces.host>` → `cbt-app:8080` with SSL redirect on `:443` |

**Upgrading Couchbase Traces:**
- **From v1.1.x to v1.2.x:** requires `CBT_MASTER_KEY` (secret `cbt-master-key`, created by `infra/gke/create-secrets.sh`); production images refuse to start without it. On first start `cbt-app` migrates the `cbt_meta` schema from v6 to v7 automatically (re-encrypting stored connection secrets, rewriting team-name row filters to team ids, backfilling alert `runAs`). Older images refuse to start against the v7 schema, so a rollback requires restoring a `cbt_meta` backup.
- **From v1.2.x to v1.3.0:** no new secrets, values, or env vars. The `cbt-setup` pre-upgrade hook creates the `cbt_meta.app.upload_chunks` collection (7-day `maxTTL`; chunk staging defaults to `CBT_UPLOAD_STAGING=couchbase`) and the `ix_audit_team_ts_id` / `ix_audit_ts_id` indexes (metadata schema v8). The superseded `ix_audit_team_ts` / `ix_audit_ts` indexes are unused and may be dropped. Query response column `type` values are now SQL++ types, and `GET /security/audit-logs` pages by `cursor` instead of `offset`; the demo only uses the UI, so nothing here consumes the old shapes.
- **Procedure (every upgrade):** bump the image tags and `appVersion` (and the chart `version`) in `charts/30-couchbase-traces`, run `make lint`, confirm the Couchbase cluster is `Balanced` with no rebalance in progress (`cbt-setup` runs DDL), then `helm upgrade logdemo-traces charts/30-couchbase-traces` with `HELM_SSA_FLAGS` and the traces host (`make up` does this along with the other charts). Verify `cbt-setup` completed, the new pods are `Running`, and the UI health endpoint returns 200.
- The optional `couchbase-traces-reporter` image is not deployed by this chart.

## Repository layout

```text
couchbase-log-search-demo/
  README.md
  Makefile
  .env.example
  .github/workflows/ci.yaml
  .cursor/rules/
  infra/gke/
    logdemo.tfvars
    create-registry.sh
    create-ingress-ip.sh
    create-secrets.sh
    setup-iam.sh
    setup-public-ca.sh     # ClusterIssuer google-public-ca (Google Public CA, DNS-01)
    cleanup-public-ca.sh
  charts/
    00-operators/          # Strimzi, Couchbase Autonomous Operator, External Secrets
    10-platform/           # ExternalSecrets, Kafka, Connect, Couchbase (logs/otel/cbt_meta), users, init Job
    20-apps/               # Logstash, generator, sink connector, Grafana, Couchbase UI Ingress
    30-couchbase-traces/   # Couchbase Traces v1.3.0 (cbt-setup, cbt-ingest, cbt-otel-collector, cbt-app, Ingress)
  images/
    kafka-connect-couchbase/Dockerfile
    grafana-couchbase/Dockerfile
  generator/               # Java 21 Spring Boot simulator (Maven + Jib)
  dashboards/              # Grafana dashboard JSON
  docs/
    implementation-plan.md
    demo-script.md
    search-cookbook.md
    grafana-query-sketches.md
    search-rest-check.sh
```

## Secrets

Twelve secrets live in Google Secret Manager and sync into Kubernetes via `ExternalSecret` resources against `gcsm-store`:

| Secret Manager name | Kubernetes Secret | Used by |
| --- | --- | --- |
| `logdemo-cb-admin-password` | `cb-logdemo-auth` | `CouchbaseCluster` admin secret, `cb-logdemo-init`, `cbt-setup` |
| `logdemo-cb-sink-password` | `cb-user-kafka-sink` | `CouchbaseUser` `kafka-sink`, Kafka Connect |
| `logdemo-cb-grafana-password` | `cb-user-grafana-ro` | `CouchbaseUser` `grafana-ro`, Grafana data source |
| `logdemo-cb-analyst-password` | `cb-user-demo-analyst` | `CouchbaseUser` `demo-analyst` |
| `logdemo-cb-cbt-meta-password` | `cb-user-cbt-meta` | `CouchbaseUser` `cbt-meta`, `cbt-app` metadata store |
| `logdemo-cb-cbt-query-password` | `cb-user-cbt-query` | `CouchbaseUser` `cbt-query`, `cbt-app` `DEFAULT_CONNECTIONS` |
| `logdemo-cb-cbt-ingest-password` | `cb-user-cbt-ingest` | `CouchbaseUser` `cbt-ingest`, `cbt-ingest` |
| `logdemo-cbt-ingest-token` | `cbt-ingest-token` | Bearer token shared by `cbt-app`, `cbt-otel-collector`, and `cbt-ingest` |
| `logdemo-cbt-api-key` | `cbt-api-key` | `CBT_API_KEY` for `cbt-app` and `cbt-otel-collector` |
| `logdemo-cbt-session-secret` | `cbt-session-secret` | `EXPRESS_SESSION_SECRET` for `cbt-app` |
| `logdemo-cbt-master-key` | `cbt-master-key` | `CBT_MASTER_KEY` for `cbt-app` (32-byte / 64-hex AES-256-GCM key for stored connection, webhook, and SSO secrets; required since v1.2.0). Keep it stable: changing or losing it makes stored secrets unreadable |
| `logdemo-grafana-admin-password` | `grafana-admin` | Grafana admin login |

## Acceptance criteria

- `make lint` passes (`helm lint` across all four charts).
- `make test` passes (Java generator unit tests).
- No secret values, live hostnames, DNS zones, or LoadBalancer IPs are committed to git.
- All pods in namespace `logdemo` (`cb-logdemo-000*`, `logdemo-dual-0`, `logdemo-connect-connect-0`, `logstash`, `generator`, `grafana`, `cbt-ingest`, `cbt-app`, `cbt-otel-collector`) reach `Ready`, and MOI indexer state is `Active` (not `Paused`).
- `cbt-setup` completes with exit code `0`, provisioning `otel.default.*`, `cbt_meta.app.*`, GSI/FTS indexes, and `meta::schema`.
- Certificates `traces-tls`, `grafana-tls`, and `couchbase-ui-tls` are `Ready=True`, and `https://<traces.host>/api/health` and `https://<grafana.host>/api/health` return HTTP `200`.
- Discover MVP resources (`Deployment/discover`, `Service/discover`, `Ingress/discover`, `Certificate/discover-tls`, `Secret/discover-tls`, `CouchbaseScope/logs-discover`, `CouchbaseUser/discover-app`, and Discover GSM/ExternalSecret objects) are absent from both the repository and the GKE cluster.
