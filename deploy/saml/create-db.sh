#!/usr/bin/env bash
# Creates Keycloak's own role and database on ZeroDay's existing Postgres (the compose service `db`).
# Idempotent: an existing role or database is left alone. The password goes in on stdin, never argv.
#
#   deploy/saml/create-db.sh [--env-file deploy/saml/generated/saml.env]
#
# Needs the `db` service running: docker compose -f docker-compose.yml up -d db
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
ENV_FILE="$HERE/generated/saml.env"
[[ "${1:-}" == "--env-file" ]] && ENV_FILE="${2:?--env-file needs a path}"
[[ -r "$ENV_FILE" ]] || { echo "error: $ENV_FILE not found; run deploy/saml/setup.sh first" >&2; exit 1; }

# Read the one value needed. Never echoed.
KC_DB_PASSWORD="$(sed -n 's/^KC_DB_PASSWORD=//p' "$ENV_FILE")"
[[ -n "$KC_DB_PASSWORD" ]] || { echo "error: KC_DB_PASSWORD missing from $ENV_FILE" >&2; exit 1; }
[[ "$KC_DB_PASSWORD" =~ ^[0-9a-f]+$ ]] || { echo "error: KC_DB_PASSWORD has unexpected characters" >&2; exit 1; }

cd "$ROOT"
{
  printf '\\set kcpw %s\n' "'$KC_DB_PASSWORD'"
  cat <<'SQL'
SELECT format('CREATE ROLE keycloak LOGIN PASSWORD %L', :'kcpw')
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'keycloak') \gexec
SELECT format('ALTER ROLE keycloak WITH PASSWORD %L', :'kcpw')
WHERE EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'keycloak') \gexec
SELECT 'CREATE DATABASE keycloak OWNER keycloak'
WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = 'keycloak') \gexec
SQL
} | docker compose -f docker-compose.yml exec -T db psql -v ON_ERROR_STOP=1 -U zeroday -d zeroday -q -f -

echo "keycloak role and database are in place on the db service"
