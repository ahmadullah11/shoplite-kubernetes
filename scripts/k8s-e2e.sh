#!/usr/bin/env bash
# ShopLite end-to-end check through the public frontend path.
#
# Usage:
#   bash scripts/k8s-e2e.sh [BASE_URL] [PRODUCT_ID] [QUANTITY]
#
# Defaults create one Keyboard order (product 1, quantity 2) through Nginx:
#   BASE_URL=http://127.0.0.1:8088  PRODUCT_ID=1  QUANTITY=2
#
# Start the tunnel in another terminal first:
#   kubectl -n shoplite port-forward svc/frontend 8088:80
# or use the URL printed by:
#   minikube service frontend -n shoplite --url
#
# This script CHANGES DATA: it creates an order and reserves stock. That is the
# point of the test. Re-running it decrements stock again.
set -euo pipefail

BASE_URL="${1:-http://127.0.0.1:8088}"
PRODUCT_ID="${2:-1}"
QUANTITY="${3:-2}"

section() {
  printf '\n=== %s ===\n' "$1"
}

# Wait for the tunnel/port-forward to accept requests.
for _ in $(seq 1 20); do
  if curl -fsS "$BASE_URL/healthz" >/dev/null 2>&1; then
    break
  fi
  sleep 1
done

section "Frontend health"
curl -fsS "$BASE_URL/healthz"
printf '\n'

section "Catalog health"
curl -fsS "$BASE_URL/api/catalog/health"
printf '\n'

section "Inventory health"
curl -fsS "$BASE_URL/api/inventory/health"
printf '\n'

section "Orders health"
curl -fsS "$BASE_URL/api/orders/health"
printf '\n'

section "Products"
curl -fsS "$BASE_URL/api/catalog/products"
printf '\n'

section "Stock before (product $PRODUCT_ID)"
curl -fsS "$BASE_URL/api/inventory/stock/$PRODUCT_ID"
printf '\n'

section "Create order (product $PRODUCT_ID, quantity $QUANTITY)"
response="$(
  curl -sS -w '\n%{http_code}' \
    -X POST \
    -H 'Content-Type: application/json' \
    -d "{\"productId\":$PRODUCT_ID,\"quantity\":$QUANTITY}" \
    "$BASE_URL/api/orders/orders"
)"
body="${response%$'\n'*}"
status="${response##*$'\n'}"
printf 'HTTP %s\n%s\n' "$status" "$body"

section "Order list"
curl -fsS "$BASE_URL/api/orders/orders"
printf '\n'

section "Stock after (product $PRODUCT_ID)"
curl -fsS "$BASE_URL/api/inventory/stock/$PRODUCT_ID"
printf '\n'

if [[ "$status" != "201" ]]; then
  echo "ERROR: expected HTTP 201 from order creation, got $status" >&2
  exit 1
fi
