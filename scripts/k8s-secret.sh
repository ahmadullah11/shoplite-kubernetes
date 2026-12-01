#!/usr/bin/env bash
# Create the local database Secret exactly once.
#
# Why this script exists:
#   - The password must never be committed to Git, so the Secret manifest is
#     generated locally and listed in .gitignore.
#   - The inventory service builds a PostgreSQL DSN by string interpolation
#     (postgres://user:password@host/db). A base64-style password can contain
#     characters such as @ : / ? # that break that URL. Hex output is safe.
#   - PostgreSQL only reads POSTGRES_PASSWORD on FIRST initialisation of an
#     empty PGDATA. Regenerating the Secret later does not change the database
#     role, so the script refuses to rotate a password when data already exists.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SECRET_FILE="$ROOT_DIR/k8s/database/secret.yaml"
NAMESPACE="shoplite"
SECRET_NAME="shoplite-db"

if ! kubectl get namespace "$NAMESPACE" >/dev/null 2>&1; then
  echo "Namespace $NAMESPACE does not exist; applying k8s/namespace.yaml first."
  kubectl apply -f "$ROOT_DIR/k8s/namespace.yaml"
fi

# Never silently change the password of a database that already has a volume.
if kubectl get pvc postgres-data -n "$NAMESPACE" >/dev/null 2>&1; then
  if ! kubectl get secret "$SECRET_NAME" -n "$NAMESPACE" >/dev/null 2>&1; then
    echo "ERROR: PVC postgres-data exists but Secret $SECRET_NAME is missing." >&2
    echo "Generating a new password now would make the existing database unreachable." >&2
    echo "Restore the original Secret, or intentionally delete the PVC to start over." >&2
    exit 1
  fi
fi

if kubectl get secret "$SECRET_NAME" -n "$NAMESPACE" >/dev/null 2>&1; then
  echo "Secret $SECRET_NAME already exists in namespace $NAMESPACE; leaving it unchanged."
  exit 0
fi

if [[ -f "$SECRET_FILE" ]]; then
  echo "Applying existing local Secret file: $SECRET_FILE"
  kubectl apply -f "$SECRET_FILE"
  exit 0
fi

umask 077
PASSWORD="$(openssl rand -hex 24)"

cat >"$SECRET_FILE" <<EOF
apiVersion: v1
kind: Secret
metadata:
  name: $SECRET_NAME
  namespace: $NAMESPACE
  labels:
    app.kubernetes.io/name: postgres
    app.kubernetes.io/component: database
    app.kubernetes.io/part-of: shoplite
type: Opaque
stringData:
  # Both PostgreSQL (POSTGRES_PASSWORD) and the backends (DB_PASSWORD)
  # reference this one key, so they can never disagree.
  password: "$PASSWORD"
EOF
chmod 600 "$SECRET_FILE"

kubectl apply -f "$SECRET_FILE"
echo "Generated a new hex password and created Secret $SECRET_NAME."
echo "The password is stored in $SECRET_FILE (gitignored, mode 600)."
