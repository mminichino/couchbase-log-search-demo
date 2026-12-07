#!/usr/bin/env bash
# Generate random values and create the twelve Secret Manager secrets.
# Values are piped into gcloud and never written to disk or the repo.
set -euo pipefail

PROJECT="${PROJECT:-$(gcloud config get-value project)}"

SECRETS=(
  logdemo-cb-admin-password
  logdemo-cb-sink-password
  logdemo-cb-grafana-password
  logdemo-cb-analyst-password
  logdemo-cb-cbt-meta-password
  logdemo-cb-cbt-query-password
  logdemo-cb-cbt-ingest-password
  logdemo-cbt-ingest-token
  logdemo-cbt-api-key
  logdemo-cbt-session-secret
  logdemo-cbt-master-key
  logdemo-grafana-admin-password
)

# Couchbase Operator rejects passwords containing: ()<>,;:\"/[]?={}
# 48-char hex (192 bits) satisfies CAO rules, JSON interpolation, and CBT_INGEST_TOKEN >= 32 chars.
rand_alnum() {
  openssl rand -hex 24 | tr -d '\n'
}
rand_app() {
  openssl rand -base64 32 | tr -d '\n' | tr '+/' '-_' | tr -d '='
}
# Couchbase Traces CBT_MASTER_KEY: exactly 32 bytes as 64 hex characters (AES-256-GCM).
rand_master_key() {
  openssl rand -hex 32 | tr -d '\n'
}
rand_for() {
  case "$1" in
    logdemo-cbt-master-key) rand_master_key ;;
    logdemo-cb-*|logdemo-cbt-*) rand_alnum ;;
    *) rand_app ;;
  esac
}

for name in "${SECRETS[@]}"; do
  if gcloud secrets describe "${name}" --project="${PROJECT}" >/dev/null 2>&1; then
    echo "Secret ${name} already exists; leaving current versions unchanged"
    continue
  fi
  rand_for "${name}" | gcloud secrets create "${name}" \
    --project="${PROJECT}" \
    --replication-policy=automatic \
    --data-file=-
  echo "Created secret ${name}"
done

echo "Done. Read a value with: gcloud secrets versions access latest --secret=<name>"
