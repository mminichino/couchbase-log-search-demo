#!/usr/bin/env bash
# Remove the Google Public CA ClusterIssuer, its Secrets, and the cert-manager DNS IAM binding.
# Existing TLS Secrets keep serving until they expire; switch charts back to self-signed first.
set -euo pipefail

PROJECT="${PROJECT:-$(gcloud config get-value project 2>/dev/null)}"
DNS_ZONE="${DNS_ZONE:-usc1-demo-gcp-unix-us-com}"
ISSUER_NAME="${ISSUER_NAME:-google-public-ca}"
CM_NAMESPACE="${CM_NAMESPACE:-cert-manager}"
CM_KSA="${CM_KSA:-cert-manager}"

PROJECT_NUMBER="$(gcloud projects describe "${PROJECT}" --format='value(projectNumber)')"
MEMBER="principal://iam.googleapis.com/projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/${PROJECT}.svc.id.goog/subject/ns/${CM_NAMESPACE}/sa/${CM_KSA}"

kubectl delete clusterissuer "${ISSUER_NAME}" --ignore-not-found
kubectl -n "${CM_NAMESPACE}" delete secret "${ISSUER_NAME}-eab" "${ISSUER_NAME}-account" --ignore-not-found
tmp="$(mktemp)"
gcloud dns managed-zones get-iam-policy "${DNS_ZONE}" --project="${PROJECT}" --format=json >"${tmp}"
python3 - "${tmp}" "${MEMBER}" <<'PY'
import json, sys
path, member = sys.argv[1:3]
pol = json.load(open(path))
for b in list(pol.get("bindings", [])):
    if b["role"] == "roles/dns.admin" and member in b["members"]:
        b["members"].remove(member)
        if not b["members"]:
            pol["bindings"].remove(b)
json.dump(pol, open(path, "w"))
PY
gcloud dns managed-zones set-iam-policy "${DNS_ZONE}" --policy-file="${tmp}" --project="${PROJECT}" >/dev/null || true
rm -f "${tmp}"
echo "Removed ${ISSUER_NAME} (the publicca API is left enabled)"
