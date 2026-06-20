#!/usr/bin/env bash
# =============================================================================
# scripts/postgresql/restore.sh — DX NetOps PostgreSQL Restore Script
# Usage: ./restore.sh --file /path/to/backup.pgdump [--database portal]
#        ./restore.sh --s3-key postgresql/portal/20240115_020000_portal.pgdump
# =============================================================================
set -euo pipefail

PG_HOST="${PGHOST:-localhost}"
PG_PORT="${PGPORT:-5432}"
PG_USER="${PGUSER:-portal_admin}"
PG_DATABASE="${PGDATABASE:-portal}"
BACKUP_FILE=""
S3_BUCKET="${BACKUP_S3_BUCKET:-}"
S3_KEY=""
DROP_AND_RECREATE=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --file)      BACKUP_FILE="$2"; shift 2 ;;
    --database)  PG_DATABASE="$2"; shift 2 ;;
    --s3-key)    S3_KEY="$2"; shift 2 ;;
    --s3-bucket) S3_BUCKET="$2"; shift 2 ;;
    --drop)      DROP_AND_RECREATE=true; shift ;;
    --help|-h)
      echo "Usage: $0 --file <backup.pgdump> | --s3-key <key> [--database <name>] [--drop]"
      exit 0 ;;
    *) echo "Unknown argument: $1"; exit 1 ;;
  esac
done

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*"; }

# ── Download from S3 if needed ────────────────────────────────────────────────
if [[ -n "$S3_KEY" ]] && [[ -z "$BACKUP_FILE" ]]; then
  BACKUP_FILE="/tmp/$(basename "$S3_KEY")"
  log "Downloading from s3://${S3_BUCKET}/${S3_KEY}..."
  aws s3 cp "s3://${S3_BUCKET}/${S3_KEY}" "$BACKUP_FILE"
fi

if [[ -z "$BACKUP_FILE" ]]; then
  echo "ERROR: Specify --file or --s3-key"; exit 1
fi

if [[ ! -f "$BACKUP_FILE" ]]; then
  echo "ERROR: Backup file not found: $BACKUP_FILE"; exit 1
fi

# ── Safety confirmation ───────────────────────────────────────────────────────
echo ""
echo "⚠️  WARNING: This will restore database '${PG_DATABASE}' on ${PG_HOST}:${PG_PORT}"
echo "   Backup file: ${BACKUP_FILE}"
echo "   Drop and recreate: ${DROP_AND_RECREATE}"
echo ""
read -rp "Type 'YES' to confirm: " CONFIRM
if [[ "$CONFIRM" != "YES" ]]; then
  echo "Restore cancelled."
  exit 0
fi

# ── Verify backup file ────────────────────────────────────────────────────────
log "Verifying backup file..."
pg_restore --list "$BACKUP_FILE" > /dev/null

# ── Drop and recreate database (if requested) ─────────────────────────────────
if [[ "$DROP_AND_RECREATE" == "true" ]]; then
  log "Dropping and recreating database ${PG_DATABASE}..."
  psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d postgres \
    -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname='${PG_DATABASE}';"
  psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d postgres \
    -c "DROP DATABASE IF EXISTS ${PG_DATABASE};"
  psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d postgres \
    -c "CREATE DATABASE ${PG_DATABASE} OWNER ${PG_USER} ENCODING 'UTF8';"
fi

# ── Restore ───────────────────────────────────────────────────────────────────
log "Restoring ${PG_DATABASE} from ${BACKUP_FILE}..."
pg_restore \
  --host="$PG_HOST" \
  --port="$PG_PORT" \
  --username="$PG_USER" \
  --dbname="$PG_DATABASE" \
  --verbose \
  --no-password \
  --exit-on-error \
  "$BACKUP_FILE"

log "✅ Restore complete. Verify with: psql -d ${PG_DATABASE} -c '\dt'"
