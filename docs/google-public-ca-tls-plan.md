# Plan: browser-trusted TLS with Google Public CA (cert-manager + Cloud DNS)

Replaces the cert-manager **self-signed** Certificates for Couchbase Traces, Grafana, and the Couchbase UI with certificates issued by **Google Trust Services (Google Public CA)** over ACME, validated with **DNS-01 against Cloud DNS**. HAProxy Ingress, hostnames, Ingress annotations, and TLS Secret names are unchanged; only the `issuerRef` on each `Certificate` changes.

Not used: Google CAS (private CA, not browser-trusted) and GCE `ManagedCertificate` / Certificate Manager (would replace HAProxy).

## 1. File / module structure

| Path | Change | Role |
|---|---|---|
| `infra/gke/setup-public-ca.sh` | new | Idempotent: enable `publicca` API, grant cert-manager DNS access (Workload Identity), create EAB Secret, apply `ClusterIssuer`, wait for Ready |
| `infra/gke/cleanup-public-ca.sh` | new | Optional: delete ClusterIssuer, Secrets, and IAM binding |
| `charts/20-apps/values.yaml`, `templates/certificates.yaml` | change | `ingress.issuerKind` / `ingress.issuerName` (default `ClusterIssuer` / `google-public-ca`); self-signed `Issuer` only when `ingress.createSelfSignedIssuer=true` |
| `charts/30-couchbase-traces/values.yaml`, `templates/ingress.yaml` | change | `ingress.issuerKind` (new), `issuerName` default `google-public-ca`, `createIssuer` default `false` |
| `charts/*/templates/NOTES.txt` | change | Wording |
| `Makefile` | change | `make tls` target (runs the script); `make cluster` calls it; `make url` also prints the issuer name |
| `.github/workflows/ci.yaml` | change | Lint `30-couchbase-traces` too |
| `README.md`, `docs/implementation-plan.md`, `docs/demo-script.md` | change | Remove "browsers warn"; document the issuer and the one-time setup |

Relationship: the `ClusterIssuer` is cluster-scoped and shared, so it lives in `infra/gke` (not in either Helm release). Both charts only reference it by name. This avoids two releases owning one object.

## 2. Interfaces and signatures

`infra/gke/setup-public-ca.sh [--dry-run]`. Environment (all optional):

| Variable | Default |
|---|---|
| `PROJECT` | `gcloud config get-value project` |
| `DNS_ZONE` | `usc1-demo-gcp-unix-us-com` (Cloud DNS managed-zone **name**, public) |
| `ACME_EMAIL` | `gcloud config get-value account` |
| `ISSUER_NAME` | `google-public-ca` |
| `ACME_SERVER` | `https://dv.acme-v02.api.pki.goog/directory` (test: `https://dv.acme-v02.test-api.pki.goog/directory`) |
| `CM_NAMESPACE` / `CM_KSA` | `cert-manager` / `cert-manager` |

Exit 0 on success or no-op, non-zero on any failed precondition. Never prints or writes the EAB HMAC key.

Chart values:

```yaml
# 20-apps and 30-couchbase-traces (ingress.*)
ingress:
  issuerKind: ClusterIssuer     # Issuer | ClusterIssuer
  issuerName: google-public-ca
  createSelfSignedIssuer: false # 20-apps; 30-couchbase-traces keeps the name createIssuer
```

ClusterIssuer (applied by the script, nothing secret in git):

```yaml
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata: { name: google-public-ca }
spec:
  acme:
    server: https://dv.acme-v02.api.pki.goog/directory
    email: <ACME_EMAIL>
    privateKeySecretRef: { name: google-public-ca-account }
    externalAccountBinding:
      keyID: <EAB key id>
      keySecretRef: { name: google-public-ca-eab, key: secret }
      keyAlgorithm: HS256
    solvers:
      - dns01:
          cloudDNS: { project: <PROJECT>, hostedZoneName: <DNS_ZONE> }
```

## 3. Data models

- **Secret `cert-manager/google-public-ca-eab`**: key `secret` = base64url HMAC key from `gcloud publicca external-account-keys create`. One-time use for ACME account registration.
- **Secret `cert-manager/google-public-ca-account`**: ACME account private key (created by cert-manager).
- **IAM**: member `principal://iam.googleapis.com/projects/<PROJECT_NUMBER>/locations/global/workloadIdentityPools/<PROJECT>.svc.id.goog/subject/ns/cert-manager/sa/cert-manager` with `roles/dns.admin` **on the one managed zone only**. This is GKE Workload Identity Federation (direct principal), so there is no GSA and no annotation on the Helm-owned cert-manager ServiceAccount (no drift on cert-manager upgrades).
- **Certificates** (unchanged names): `traces-tls`, `grafana-tls`, `couchbase-ui-tls` in `logdemo`; each has one `dnsName` (the Ingress host). Validation: hostnames must be inside the Cloud DNS zone, and public CAA records must not exclude `pki.goog` (none exist today).

## 4. Error handling

| Failure | Detection | Handling |
|---|---|---|
| `kubectl` / `gcloud` unauthenticated or no cluster | script preflight (`kubectl get ns cert-manager`, `gcloud dns managed-zones describe`) | Exit with a clear message before any change |
| `publicca` API disabled / no permission | `gcloud services enable` fails | Exit; needs `serviceusage` admin |
| Caller lacks `dns.managedZones.setIamPolicy` (project editor / project IAM admin is not enough) | `set-iam-policy` returns `PERMISSION_DENIED` | A DNS admin or project owner runs the one-time zone binding (command printed by the script header), or grant project-level `roles/dns.admin` to the principal (broader; shared project). Then re-run the script |
| Zone IAM binding fails or is ineffective | Challenge stuck with `403` / `could not find zone` in `kubectl describe challenge` | Fallback: grant `dns.admin` at project level, or GSA + `iam.gke.io/gcp-service-account` on the SA |
| EAB key already consumed (issuer exists but not Ready) | ClusterIssuer `Ready=False` (`ErrRegisterACMEAccount`) | Script deletes the stale `google-public-ca-eab`/account Secrets and re-creates the EAB; documented in the script header |
| DNS-01 propagation slow | Order `pending` > 5 min | cert-manager retries with backoff; check `_acme-challenge` TXT via `dig` against zone NS |
| Reissue does not fire after `issuerRef` change | Certificate still shows the old self-signed issuer | `kubectl cert-manager renew` (or delete the TLS Secret) |
| Helm upgrade fails | `helm` non-zero | Old self-signed Certificates keep serving until reissued, so rollback is `helm rollback` plus `kubectl apply` of the previous Issuer |

## 5. Edge cases

- **Idempotency:** re-running the script with an existing Ready ClusterIssuer is a no-op (does not mint another EAB key).
- **Two releases, one issuer:** both charts reference the same `ClusterIssuer`; neither owns it.
- **Old Issuers:** `logdemo-selfsigned` and `cbt-selfsigned` are removed by `helm upgrade`. Existing TLS Secrets keep serving until the new cert is issued, so there's no outage.
- **Empty host:** charts still render nothing when a host is unset (current behavior preserved).
- **Concurrent orders:** three certs request at once. This is well inside Google Public CA quotas, and cert-manager `--max-concurrent-challenges=60` is fine.
- **Renewal:** Google Public CA certs are 90-day; cert-manager renews at 2/3 lifetime automatically via DNS-01, so no HTTP reachability is needed.
- **Unrelated certs:** the `argocd` self-signed Issuer and other namespaces are untouched.
- **Partial failure:** if only some certs issue, the others stay self-signed. Each is independent.
- **Secrets hygiene:** the EAB key is piped from `gcloud` into `kubectl` and never lands on disk or in git (gitleaks stays clean). No project numbers or hostnames are committed beyond the existing chart placeholders.

## 6. Acceptance criteria

1. `helm lint` passes for all four charts (CI lints all four). `helm template` renders `issuerRef: {kind: ClusterIssuer, name: google-public-ca}` for the three Certificates and no self-signed `Issuer` by default.
2. `kubectl get clusterissuer google-public-ca` shows `READY=True`.
3. `traces-tls`, `grafana-tls`, `couchbase-ui-tls` are `Ready=True`, and `kubectl get secret <name> -o jsonpath='{.data.tls\.crt}'` decodes to a cert whose issuer is `Google Trust Services` (not self-signed) with the matching SAN.
4. `curl -sS https://<host>/…` succeeds **without `-k`** for all three hosts, using the macOS system trust store (`curl --cacert` not needed). `https://<traces.host>/api/health` and `https://<grafana.host>/api/health` return 200, and the Couchbase UI returns 200/302.
5. HTTP on port 80 still redirects to 443.
6. Re-running `infra/gke/setup-public-ca.sh` is a no-op, and the docs no longer say browsers warn.
7. Everything is committed on `mm--google-public-ca-tls` and pushed. Nothing is pushed to `main`.
