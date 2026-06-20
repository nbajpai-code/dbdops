#!/usr/bin/env bash
# =============================================================================
# scripts/postgresql/backup.sh — DX NetOps PostgreSQL Backup Script
# Usage: ./backup.sh [--database portal] [--s3-bucket my-bucket]
# =============================================================================
set -euo pipefail

# ── Configuration (override via environment or flags) ────────────────────────
PG_HOST="${PGHOST:-localhost}"
PG_PORT="${PGPORT:-5432}"
PG_USER="${PGUSER:-portal_admin}"
PG_DATABASE="${PGDATABASE:-portal}"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/postgresql}"
RETAIN_DAYS="${RETAIN_DAYS:-7}"
S3_BUCKET="${BACKUP_S3_BUCKET:-}"
LOG_FILE="${BACKUP_DIR}/backup.log"

TIMESTAMP=$(date +"%Y%m%d_%H%M%S")
BACKUP_FILE="${BACKUP_DIR}/${TIMESTAMP}_${PG_DATABASE}.pgdump"

# ── Parse arguments ──────────────────────────────────────────────────────────
while [[ $# -gt 0 ]]; do
  case "$1" in
    --database) PG_DATABASE="$2"; shift 2 ;;
    --s3-bucket) S3_BUCKET="$2"; shift 2 ;;
    --help|-h)
      echo "Usage: $0 [--database <name>] [--s3-bucket <bucket>]"
      exit 0 ;;
    *) echo "Unknown argument: $1"; exit 1 ;;
  esac
done

# ── Logging ──────────────────────────────────────────────────────────────────
mkdir -p "$BACKUP_DIR"
exec > >(tee -a "$LOG_FILE") 2>&1

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*"; }

log "========================================="
log "PostgreSQL Backup Started"
log "Host: ${PG_HOST}:${PG_PORT}, DB: ${PG_DATABASE}"
log "========================================="

# ── Verify PostgreSQL is reachable ────────────────────────────────────────────
if ! pg_isready -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -t 10 > /dev/null 2>&1; then
  log "ERROR: Cannot connect to PostgreSQL at ${PG_HOST}:${PG_PORT}"
  exit 1
fi

# ── Run pg_dump ───────────────────────────────────────────────────────────────
log "Running pg_dump for database: ${PG_DATABASE}..."
pg_dump \
  --host="$PG_HOST" \
  --port="$PG_PORT" \
  --username="$PG_USER" \
  --format=custom \
  --compress=9 \
  --verbose \
  --no-password \
  "$PG_DATABASE" > "$BACKUP_FILE"

BACKUP_SIZE=$(du -sh "$BACKUP_FILE" | cut -f1)
log "Backup complete: ${BACKUP_FILE} (${BACKUP_SIZE})"

# ── Verify backup integrity ───────────────────────────────────────────────────
log "Verifying backup integrity with pg_restore --list..."
if ! pg_restore --list "$BACKUP_FILE" > /dev/null 2>&1; then
  log "ERROR: Backup integrity check failed!"
  rm -f "$BACKUP_FILE"
  exit 1
fi
log "Backup integrity verified."

# ── Upload to S3 ─────────────────────────────────────────────────────────────
if [[ -n "$S3_BUCKET" ]]; then
  S3_KEY="postgresql/${PG_DATABASE}/$(basename "$BACKUP_FILE")"
  log "Uploading to s3://${S3_BUCKET}/${S3_KEY}..."
  aws s3 cp "$BACKUP_FILE" "s3://${S3_BUCKET}/${S3_KEY}" \
    --sse aws:kms \
    --storage-class STANDARD_IA
  log "S3 upload complete."
fi

# ── Rotate old backups ────────────────────────────────────────────────────────
log "Removing backups older than ${RETAIN_DAYS} days..."
find "$BACKUP_DIR" -name "*.pgdump" -mtime "+${RETAIN_DAYS}" -delete -print | \
  while read -r f; do log "Deleted: $f"; done

log "Backup job finished successfully."
