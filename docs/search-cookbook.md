# Search cookbook

Worked queries against `logs.app.events` (scoped Search index `logs.app.events_fts`). Sign in to the Couchbase Web Console as **`demo-analyst`**, never as Administrator.

Couchbase Traces URL: whatever `make url` prints for Couchbase Traces (`https://<traces.host>`). Select the **App Events** source in the Search view.

## 1. Payment errors (payment-outage)

Couchbase Traces Search (Lucene):

```text
service:payments AND level:ERROR
```

Couchbase FTS query string:

```text
+service:payments +level:ERROR
```

SQL++:

```sql
SELECT META(e).id, e.ts, e.service, e.`level`, e.message, e.trace_id, e.scenario
FROM logs.app.events AS e
WHERE SEARCH(e, "+service:payments +level:ERROR",
             {"index": "logs.app.events_fts"})
ORDER BY e.ts DESC
LIMIT 50;
```

REST (`POST` body):

```json
{
  "query": { "query": "+service:payments +level:ERROR" },
  "size": 10,
  "sort": ["-ts"]
}
```

## 2. Timeout wording in payments

Couchbase Traces Search (Lucene):

```text
service:payments AND level:ERROR AND timeout
```

SQL++:

```sql
SELECT META(e).id, e.ts, e.message, e.trace_id
FROM logs.app.events AS e
WHERE SEARCH(e, "+service:payments +level:ERROR timeout",
             {"index": "logs.app.events_fts"})
ORDER BY e.ts DESC
LIMIT 25;
```

## 3. Latency creep on catalog (slow requests)

After starting `latency-creep`:

Couchbase Traces Search (Lucene):

```text
service:catalog AND duration_ms:>500
```

SQL++:

```sql
SELECT META(e).id, e.ts, e.http_path, e.duration_ms, e.scenario
FROM logs.app.events AS e
WHERE SEARCH(e, "+service:catalog +duration_ms:>500",
             {"index": "logs.app.events_fts"})
ORDER BY e.duration_ms DESC
LIMIT 50;
```

## 4. Auth attack failed logins

After starting `auth-attack`:

Couchbase Traces Search (Lucene):

```text
service:auth AND level:WARN
```

Or narrow by path:

```text
service:auth AND http_path:"/login" AND level:WARN
```

SQL++:

```sql
SELECT e.client_ip, COUNT(*) AS c
FROM logs.app.events AS e
WHERE SEARCH(e, "+service:auth +level:WARN",
             {"index": "logs.app.events_fts"})
GROUP BY e.client_ip
ORDER BY c DESC
LIMIT 10;
```

## 5. Bad deploy NullPointerException

After starting `bad-deploy`:

Couchbase Traces Search (Lucene):

```text
service:orders AND exception_class:"java.lang.NullPointerException"
```

SQL++:

```sql
SELECT e.version, e.exception_class, COUNT(*) AS c
FROM logs.app.events AS e
WHERE SEARCH(e, "+service:orders +exception_class:java.lang.NullPointerException",
             {"index": "logs.app.events_fts"})
GROUP BY e.version, e.exception_class
ORDER BY c DESC;
```

## 6. Trace drill-down

Pick a `trace_id` from any ERROR hit, then in Couchbase Traces Search (`App Events` source):

```text
trace_id:<trace_id>
```

SQL++:

```sql
SELECT e.ts, e.service, e.`level`, e.message, e.http_status, e.duration_ms
FROM logs.app.events AS e
WHERE SEARCH(e, "+trace_id:<trace_id>",
             {"index": "logs.app.events_fts"})
ORDER BY e.ts ASC
LIMIT 100;
```

## REST check

From a machine with cluster access:

```bash
./docs/search-rest-check.sh
```

The script authenticates as `demo-analyst`, runs query (1), and exits non-zero if there are no hits.
