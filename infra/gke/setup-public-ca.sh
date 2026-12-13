#!/usr/bin/env bash
# Configure browser-trusted TLS for the demo Ingresses:
#   cert-manager ClusterIssuer "google-public-ca" -> Google Public CA (ACME) with DNS-01 on Cloud DNS.
#
# Idempotent. Never writes the EAB HMAC key to disk (gcloud -> kubectl pipe only).
# If the ClusterIssuer exists but is not Ready because the one-time EAB key was already
# consumed, delete Secrets google-public-ca-eab / google-public-ca-account and re-run.
#
# Usage: ./setup-public-ca.sh [--dry-run]
set -euo pipefail

PROJECT="${PROJECT:-$(gcloud config get-value project 2>/dev/null)}"
DNS_ZONE="${DNS_ZONE:-usc1-demo-gcp-unix-us-com}"
ACME_EMAIL="${ACME_EMAIL:-$(gcloud config get-value account 2>/dev/null)}"
ISSUER_NAME="${ISSUER_NAME:-google-public-ca}"
ACME_SERVER="${ACME_SERVER:-https://dv.acme-v02.api.pki.goog/directory}"
CM_NAMESPACE="${CM_NAMESPACE:-cert-manager}"
CM_KSA="${CM_KSA:-cert-manager}"
EAB_SECRET="${ISSUER_NAME}-eab"
ACCOUNT_SECRET="${ISSUER_NAME}-account"
DRY_RUN=0
[[ "${1:-}" == "--dry-run" ]] && DRY_RUN=1

run() {
  if [[ "${DRY_RUN}" == 1 ]]; then echo "[dry-run] $*"; else "$@"; fi
}
die() { echo "ERROR: $*" >&2; exit 1; }

# --- Preflight ---------------------------------------------------------------
[[ -n "${PROJECT}" ]] || die "PROJECT is not set and gcloud has no default project"
[[ -n "${ACME_EMAIL}" ]] || die "ACME_EMAIL is not set and gcloud has no active account"
kubectl get ns "${CM_NAMESPACE}" >/dev/null 2>&1 || die "namespace ${CM_NAMESPACE} not reachable (cert-manager installed? kubectl context set?)"
kubectl get crd clusterissuers.cert-manager.io >/dev/null 2>&1 || die "cert-manager CRDs not found"
gcloud dns managed-zones describe "${DNS_ZONE}" --project="${PROJECT}" >/dev/null 2>&1 \
  || die "Cloud DNS managed zone ${DNS_ZONE} not found in ${PROJECT}"
[[ "$(gcloud dns managed-zones describe "${DNS_ZONE}" --project="${PROJECT}" --format='value(visibility)')" == "public" ]] \
  || die "zone ${DNS_ZONE} is not public; DNS-01 for a public CA needs a public zone"

PROJECT_NUMBER="$(gcloud projects describe "${PROJECT}" --format='value(projectNumber)')"
MEMBER="principal://iam.googleapis.com/projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/${PROJECT}.svc.id.goog/subject/ns/${CM_NAMESPACE}/sa/${CM_KSA}"

# --- 1. APIs -----------------------------------------------------------------
run gcloud services enable publicca.googleapis.com --project="${PROJECT}"

# --- 2. cert-manager -> Cloud DNS (direct Workload Identity principal, zone-scoped) ---
# gcloud has no add-iam-policy-binding for DNS zones: read-modify-write the zone policy (etag-protected).
update_zone_policy() { # $1 = add | remove
  local tmp; tmp="$(mktemp)"
  gcloud dns managed-zones get-iam-policy "${DNS_ZONE}" --project="${PROJECT}" --format=json >"${tmp}"
  # Exit 10 = already in desired state (skip the write; callers may lack setIamPolicy).
  local rc=0
  python3 - "${tmp}" "$1" "${MEMBER}" "roles/dns.admin" <<'PY' || rc=$?
import json, sys
path, action, member, role = sys.argv[1:5]
pol = json.load(open(path))
bindings = pol.setdefault("bindings", [])
b = next((x for x in bindings if x["role"] == role), None)
if action == "add":
    if b and member in b["members"]:
        sys.exit(10)
    if b is None:
        b = {"role": role, "members": []}; bindings.append(b)
    b["members"].append(member)
else:
    if not (b and member in b["members"]):
        sys.exit(10)
    b["members"].remove(member)
    if not b["members"]:
        bindings.remove(b)
json.dump(pol, open(path, "w"))
PY
  if [[ "${rc}" == 0 ]]; then
    gcloud dns managed-zones set-iam-policy "${DNS_ZONE}" --policy-file="${tmp}" --project="${PROJECT}" >/dev/null
  elif [[ "${rc}" != 10 ]]; then
    rm -f "${tmp}"; die "failed to compute zone IAM policy"
  fi
  rm -f "${tmp}"
}
if [[ "${DRY_RUN}" == 1 ]]; then echo "[dry-run] would bind roles/dns.admin on zone ${DNS_ZONE} to ${MEMBER}"; else update_zone_policy add; fi
[[ "${DRY_RUN}" == 1 ]] || echo "Granted roles/dns.admin on zone ${DNS_ZONE} to ${CM_NAMESPACE}/${CM_KSA}"

# --- 3. EAB credentials (only when the issuer does not exist yet) ------------
if kubectl get clusterissuer "${ISSUER_NAME}" >/dev/null 2>&1; then
  echo "ClusterIssuer ${ISSUER_NAME} already exists; not creating a new EAB key"
  EAB_KEY_ID="$(kubectl get clusterissuer "${ISSUER_NAME}" -o jsonpath='{.spec.acme.externalAccountBinding.keyID}')"
else
  [[ "${DRY_RUN}" == 1 ]] && { echo "[dry-run] would create EAB key and Secret ${EAB_SECRET}"; EAB_KEY_ID="<eab-key-id>"; } || {
    EAB_JSON="$(gcloud publicca external-account-keys create --project="${PROJECT}" --format=json 2>/dev/null)"
    EAB_KEY_ID="$(printf '%s' "${EAB_JSON}" | python3 -c 'import json,sys; print(json.load(sys.stdin)["keyId"])')"
    printf '%s' "${EAB_JSON}" | python3 -c 'import json,sys; sys.stdout.write(json.load(sys.stdin)["b64MacKey"])' \
      | kubectl -n "${CM_NAMESPACE}" create secret generic "${EAB_SECRET}" \
          --from-file=secret=/dev/stdin --dry-run=client -o yaml \
      | kubectl apply -f -
    unset EAB_JSON
    echo "Created Secret ${CM_NAMESPACE}/${EAB_SECRET}"
  }
fi

# --- 4. ClusterIssuer --------------------------------------------------------
MANIFEST="$(cat <<EOF
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata:
  name: ${ISSUER_NAME}
  labels:
    app.kubernetes.io/part-of: logdemo
spec:
  acme:
    server: ${ACME_SERVER}
    email: ${ACME_EMAIL}
    privateKeySecretRef:
      name: ${ACCOUNT_SECRET}
    externalAccountBinding:
      keyID: ${EAB_KEY_ID}
      keySecretRef:
        name: ${EAB_SECRET}
        key: secret
    solvers:
      - dns01:
          cloudDNS:
            project: ${PROJECT}
            hostedZoneName: ${DNS_ZONE}
EOF
)"
if [[ "${DRY_RUN}" == 1 ]]; then
  echo "[dry-run] would apply:"; echo "${MANIFEST}"; exit 0
fi
printf '%s\n' "${MANIFEST}" | kubectl apply -f -

echo "Waiting for ClusterIssuer ${ISSUER_NAME} to become Ready..."
if ! kubectl wait --for=condition=Ready "clusterissuer/${ISSUER_NAME}" --timeout=120s; then
  kubectl describe clusterissuer "${ISSUER_NAME}" | sed -n '/Status:/,$p' >&2
  die "ClusterIssuer not Ready (see status above)"
fi
echo "ClusterIssuer ${ISSUER_NAME} is Ready"
