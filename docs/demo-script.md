# Demo script

Presenter walkthrough for the Couchbase log analytics & traces demo. Assumes the stack is already up (`make up`) and DNS points Couchbase Traces, Grafana, and the Couchbase UI at the HAProxy LoadBalancer IP (`make url`).

Data is synthetic. TLS certificates are issued by Google Public CA and trusted by browsers (no warning).

## Before the audience arrives

1. Confirm pods: `make status` (`generator`, `logstash`, `logdemo-connect`, `cb-logdemo`, `grafana`, `cbt-app`, `cbt-ingest`, `cbt-otel-collector` Ready).
2. Print URLs: `make url`.
3. Fetch passwords (do not put them in slides):

   ```bash
   gcloud secrets versions access latest --secret=logdemo-grafana-admin-password
   gcloud secrets versions access latest --secret=logdemo-cb-analyst-password
   ```

4. Open two browser tabs:
   - **Grafana** (`https://<grafana.host>`) → folder **Logdemo** → **Executive overview** (time range **Last 15 minutes**, refresh **30s**).
   - **Couchbase Traces** (`https://<traces.host>`) → register the initial team owner if this is a fresh install (`/register`), or sign in. Confirm the **App Events** (`logs.app.events`) and OTel (`Logs`, `Traces`, `Metrics`, `Sessions`) sources are available in the Search source selector.
5. Optional third tab: Couchbase Web Console (`make url` → Couchbase UI) signed in as **`demo-analyst`**, never Administrator.

## Story in one sentence

A five-service shop emits structured JSON logs through Logstash and Kafka into Couchbase (alongside native OpenTelemetry ingest); **Grafana** shows operational charts with SQL++, and **Couchbase Traces** searches logs and traces over Couchbase Search and SQL++.

## Act 1 — Healthy baseline (Grafana)

1. On **Executive overview**, show **Events per minute by level** (mostly INFO).
2. Note **Error count (window)** is non-zero but modest in normal traffic.
3. Optionally open **Service health** (4xx/5xx by service) and **Incident review** (exception table) so the audience sees the three provisioned dashboards.

Talking point: one document shape end to end — the JSON the generator logs is what Couchbase stores and what both Grafana and Couchbase Traces read.

## Act 2 — Inject an incident

From a terminal (not in the browser):

```bash
make scenario name=payment-outage
```

This calls the generator API to run `payment-outage` for ten minutes (`payments` returns 503s; `orders` logs retries/failures).

Within about a minute on **Executive overview** (15m range, 30s refresh):

- **Error count** rises.
- **Errors by service** highlights `payments` (and related `orders` noise).
- **Events per minute by level** shows a larger ERROR band.

If panels look empty, set the time picker to **Last 15 minutes**.

Other scenarios for follow-ups: `latency-creep`, `auth-attack`, `bad-deploy` (same `make scenario name=…` form).

## Act 3 — Search & correlate the incident (Couchbase Traces)

1. In **Couchbase Traces** → **Search**, select source **App Events** (`logs.app.events`), set time range to **Last 15m**, and search (Lucene):

   ```text
   service:payments AND level:ERROR
   ```

   Show matching rows, the time-bucket histogram spike, and field values (`service`, `level`, `scenario`, `http_status`).

2. Click an error event row to open the detail drawer — point out `trace_id`, `http_status: 503`, `exception_class`, and `scenario: payment-outage`.
3. Filter by that `trace_id` (`trace_id:<trace_id>`) to see every correlated event across `gateway`, `orders`, and `payments` for that failed request, or switch to **Logs** / **Traces** sources to show native OTLP telemetry ingested via `cbt-otel-collector` → `cbt-ingest` into the `otel` bucket.
4. Save the search or pin a chart to a Couchbase Traces dashboard (stored in `cbt_meta.app.*`).
5. Optional cookbook queries: see [`search-cookbook.md`](search-cookbook.md) (timeouts, latency creep, auth WARN burst, bad-deploy exceptions).

Talking point: Scoped Search index `events_fts` and GSI `idx_events_ts` power Couchbase Traces over `logs.app.events`, while `otel.default.*` handles native OTLP logs, traces, metrics, and sessions in the same Couchbase cluster.

## Act 4 — Power-user path (optional, two minutes)

In the Couchbase Query Workbench as `demo-analyst`:

```sql
SELECT e.ts, e.service, e.`level`, e.message, e.trace_id
FROM logs.app.events AS e
WHERE SEARCH(e, "+service:payments +level:ERROR",
             {"index": "logs.app.events_fts"})
ORDER BY e.ts DESC
LIMIT 20;
```

Or Grafana **Explore** with a sketch from [`grafana-query-sketches.md`](grafana-query-sketches.md) (always include `time_range(ts_ms)`; for charts use `MILLIS_TO_STR(...) AS \`time\`` and numeric `COUNT(*)`).

## Act 5 — Close

- Dual ingest into one Couchbase platform: Logstash/Kafka (`logs.app.events`) + OpenTelemetry (`otel.default.*`).
- Two complementary lenses: **Grafana** (SQL++ operational dashboards) and **Couchbase Traces** (ad hoc Lucene/SQL++ search, trace correlation, alerts, OTLP observability).
- Incidents are scripted and repeatable: `make scenario name=payment-outage`.

Teardown when finished with the environment: `make down` (or `make destroy` only if you intend to tear down the Terraform cluster).

## Timing guide (~12 minutes)

| Minutes | Beat |
| --- | --- |
| 0–2 | Architecture one-liner + open Executive overview |
| 2–4 | Baseline charts |
| 4–6 | `make scenario name=payment-outage` + watch ERROR rise |
| 6–10 | Couchbase Traces search (`App Events`) + row detail + `trace_id` correlation |
| 10–12 | Optional SQL++ / Explore; wrap-up |
