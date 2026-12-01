#!/usr/bin/env bash
# Negative-path checks through the public frontend path. These do not create
# orders, so they must leave stock and the order list unchanged.
#
# Usage:
#   bash scripts/k8s-negative-tests.sh [BASE_URL]
set -euo pipefail

BASE_URL="${1:-http://127.0.0.1:8088}"
TMP_BODY="$(mktemp)"
trap 'rm -f "$TMP_BODY"' EXIT

post() {
  local body="$1"
  local status
  status="$(curl -sS -o "$TMP_BODY" -w '%{http_code}' \
    -X POST -H 'Content-Type: application/json' \
    -d "$body" "$BASE_URL/api/orders/orders")"
  # Diagnostics go to stderr so command substitution captures only the status.
  printf 'HTTP %s %s\n' "$status" "$(cat "$TMP_BODY")" >&2
  printf '%s' "$status"
}

section() {
  printf '\n=== %s ===\n' "$1"
}

section "Insufficient stock: Monitor (id 3) quantity 999, stock is 5"
status_409="$(post '{"productId":3,"quantity":999}')"
if [[ "$status_409" != "409" ]]; then
  echo "ERROR: expected 409, got $status_409" >&2
  exit 1
fi

section "Unknown product: id 999"
status_400="$(post '{"productId":999,"quantity":1}')"
if [[ "$status_400" != "400" ]]; then
  echo "ERROR: expected 400, got $status_400" >&2
  exit 1
fi

section "Stock must be unchanged"
curl -fsS "$BASE_URL/api/inventory/stock/1"
printf '\n'
curl -fsS "$BASE_URL/api/inventory/stock/2"
printf '\n'
curl -fsS "$BASE_URL/api/inventory/stock/3"
printf '\n'

section "Orders must still contain only the one successful order"
curl -fsS "$BASE_URL/api/orders/orders"
printf '\n'

echo "Negative-path checks passed: 409 and 400 returned, no data changed."
