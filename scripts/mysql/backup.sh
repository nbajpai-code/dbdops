#!/usr/bin/env bash
# ============================================================
# mysql/backup.sh — DX NetOps MySQL Backup Script
# ============================================================
# Purpose: Production-grade backup of MySQL SRMDB and portal
# databases. Uses mysqldump with --single-transaction for
# non-blocking InnoDB backup, GZIP compression, 7-day local
# rotation, and optional S3 upload.
#
# Features:
#   - Per-database mysqldump with --single-transaction (InnoDB)
#   - GZIP compression at level 9
#   - 7-day local backup rotation
#   - Optional S3 upload with SSE-S3 encryption
#   - Pre-backup health check
#   - Backup integrity validation (GZIP test)
#   - Timestamped logging
#   - Lock-free (uses --single-transaction + --skip-lock-tables)
#
# Usage:
#   ./backup.sh                         # Backup all MYSQL_DATABASES
#   DB_NAME=srmdb ./backup.sh           # Backup single database
#   S3_UPLOAD=true ./backup.sh          # Upload to S3 after backup
#
# Required environment variables:
#   MYSQL_HOST, MYSQL_PORT, MYSQL_USER, MYSQL_PASSWORD
#
# Optional environment variables:
#   MYSQL_DATABASES    — Space-separated list (default: srmdb portal_db)
#   BACKUP_DIR         — Local backup directory (default: /backups/mysql)
#   BACKUP_RETENTION_DAYS — Days to keep local backups (default: 7)
#   S3_UPLOAD          — true/false (default: false)
#   BACKUP_S3_BUCKET   — S3 bucket URI (default: s3://dx-netops-backups)
#   S3_PREFIX          — S3 path prefix (default: mysql)
# ============================================================

set -euo pipefail

# ---- Configuration -----------------------------------------------
SCRIPT_NAME="mysql-backup"
SCRIPT_VERSION="2.0.0"
TIMESTAMP=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
DATE_SUFFIX=$(date +"%Y%m%d_%H%M%S")

MYSQL_HOST="${MYSQL_HOST:-localhost}"
MYSQL_PORT="${MYSQL_PORT:-3306}"
MYSQL_USER="${MYSQL_USER:-backup_user}"
MYSQL_PASSWORD="${MYSQL_PASSWORD:-}"

# Databases to back up (space-separated)
MYSQL_DATABASES="${MYSQL_DATABASES:-srmdb portal_db netops_config}"
# Allow single-database override via env var
DB_NAME="${DB_NAME:-}"

BACKUP_DIR="${BACKUP_DIR:-/backups/mysql}"
BACKUP_RETENTION_DAYS="${BACKUP_RETENTION_DAYS:-7}"

S3_UPLOAD="${S3_UPLOAD:-false}"
BACKUP_S3_BUCKET="${BACKUP_S3_BUCKET:-s3://dx-netops-backups}"
S3_PREFIX="${S3_PREFIX:-mysql}"
AWS_REGION="${AWS_REGION:-us-east-1}"

LOG_DIR="/var/log/netops/db-ops/$(date +%Y-%m-%d)"
LOG_FILE="${LOG_DIR}/${SCRIPT_NAME}.log"

# Exit code tracking
BACKUP_STATUS=0  # 0=success, 1=partial_failure, 2=full_failure

# ---- Helper Functions -------------------------------------------

log() {
    local level="$1"
    shift
    local message="[$(date -u +"%Y-%m-%dT%H:%M:%SZ")] [${level}] [${SCRIPT_NAME}] $*"
    echo "${message}" | tee -a "${LOG_FILE}"
}

error_exit() {
    log "CRITICAL" "$*"
    exit 2
}

check_dependencies() {
    local missing=()
    for cmd in mysql mysqldump gzip; do
        command -v "${cmd}" &>/dev/null || missing+=("${cmd}")
    done
    if [[ "${S3_UPLOAD}" == "true" ]]; then
        command -v aws &>/dev/null || missing+=(aws)
    fi
    if [[ ${#missing[@]} -gt 0 ]]; then
        error_exit "Missing required tools: ${missing[*]}"
    fi
}

# Verify MySQL connectivity before starting backup
preflight_check() {
    log "INFO" "Running preflight connectivity check"
    if ! mysql -h"${MYSQL_HOST}" -P"${MYSQL_PORT}" -u"${MYSQL_USER}" \
            --password="${MYSQL_PASSWORD}" --connect-timeout=10 \
            -e "SELECT 1" --silent --batch &>/dev/null; then
        error_exit "Cannot connect to MySQL at ${MYSQL_HOST}:${MYSQL_PORT}"
    fi
    log "INFO" "MySQL connectivity OK"
}

# Get server version for metadata
get_server_version() {
    mysql -h"${MYSQL_HOST}" -P"${MYSQL_PORT}" -u"${MYSQL_USER}" \
        --password="${MYSQL_PASSWORD}" --skip-column-names --batch \
        -e "SELECT VERSION()" 2>/dev/null || echo "unknown"
}

# ---- Backup Functions -------------------------------------------

backup_database() {
    local db_name="$1"
    local backup_file="${BACKUP_DIR}/${db_name}_${DATE_SUFFIX}.sql.gz"
    local meta_file="${BACKUP_DIR}/${db_name}_${DATE_SUFFIX}.meta.json"

    log "INFO" "Starting backup: ${db_name} → ${backup_file}"
    local start_epoch
    start_epoch=$(date +%s)

    # Create backup directory
    mkdir -p "${BACKUP_DIR}"

    # ---- Execute mysqldump ----------------------------------------
    # Key options explained:
    #   --single-transaction : Consistent InnoDB snapshot (non-blocking)
    #   --skip-lock-tables   : Avoid LOCK TABLES for InnoDB (redundant with above)
    #   --routines           : Include stored procedures and functions
    #   --triggers           : Include triggers
    #   --events             : Include scheduled events
    #   --hex-blob           : Export BLOB data as hex (safer transport)
    #   --set-gtid-purged=OFF: Don't include GTID info (avoids restore issues)
    #   --max-allowed-packet : Large packets for big rows in SRMDB event tables
    # ---------------------------------------------------------------
    if mysqldump \
        -h"${MYSQL_HOST}" \
        -P"${MYSQL_PORT}" \
        -u"${MYSQL_USER}" \
        --password="${MYSQL_PASSWORD}" \
        --single-transaction \
        --skip-lock-tables \
        --routines \
        --triggers \
        --events \
        --hex-blob \
        --set-gtid-purged=OFF \
        --max-allowed-packet=512M \
        --compress \
        "${db_name}" 2>>"${LOG_FILE}" | gzip -9 > "${backup_file}"; then

        local end_epoch
        end_epoch=$(date +%s)
        local duration=$((end_epoch - start_epoch))
        local file_size
        file_size=$(du -sh "${backup_file}" | cut -f1)

        # Validate the gzip archive integrity
        log "INFO" "Validating backup integrity: ${backup_file}"
        if gzip -t "${backup_file}" 2>>"${LOG_FILE}"; then
            log "INFO" "Backup integrity OK"
        else
            log "ERROR" "Backup file is corrupt: ${backup_file}"
            BACKUP_STATUS=1
            return 1
        fi

        # Generate MD5 checksum for verification
        local checksum
        checksum=$(md5sum "${backup_file}" | cut -d' ' -f1)

        # Write metadata JSON
        cat > "${meta_file}" <<EOF
{
    "database": "${db_name}",
    "backup_file": "${backup_file}",
    "timestamp": "${TIMESTAMP}",
    "date_suffix": "${DATE_SUFFIX}",
    "source_host": "${MYSQL_HOST}",
    "mysql_version": "$(get_server_version)",
    "file_size": "${file_size}",
    "duration_seconds": ${duration},
    "md5_checksum": "${checksum}",
    "script_version": "${SCRIPT_VERSION}",
    "compression": "gzip-9",
    "s3_uploaded": false
}
EOF

        log "INFO" "Backup complete: ${db_name} | Size: ${file_size} | Duration: ${duration}s | MD5: ${checksum}"

        # Upload to S3 if requested
        if [[ "${S3_UPLOAD}" == "true" ]]; then
            upload_to_s3 "${backup_file}" "${meta_file}" "${db_name}"
        fi

    else
        log "ERROR" "mysqldump failed for database: ${db_name}"
        rm -f "${backup_file}" 2>/dev/null || true
        BACKUP_STATUS=1
        return 1
    fi
}

# ---- S3 Upload ---------------------------------------------------
upload_to_s3() {
    local backup_file="$1"
    local meta_file="$2"
    local db_name="$3"
    local s3_path="${BACKUP_S3_BUCKET}/${S3_PREFIX}/${db_name}/$(basename "${backup_file}")"
    local s3_meta_path="${BACKUP_S3_BUCKET}/${S3_PREFIX}/${db_name}/$(basename "${meta_file}")"

    log "INFO" "Uploading to S3: ${s3_path}"

    # Upload compressed backup with SSE-S3 encryption
    if aws s3 cp "${backup_file}" "${s3_path}" \
        --sse AES256 \
        --storage-class STANDARD_IA \
        --region "${AWS_REGION}" \
        --no-progress 2>>"${LOG_FILE}"; then

        # Update metadata with S3 upload status
        local tmp_meta
        tmp_meta=$(mktemp)
        jq --arg s3_path "${s3_path}" '.s3_uploaded = true | .s3_path = $s3_path' \
            "${meta_file}" > "${tmp_meta}" && mv "${tmp_meta}" "${meta_file}"

        # Upload metadata file
        aws s3 cp "${meta_file}" "${s3_meta_path}" \
            --sse AES256 \
            --region "${AWS_REGION}" \
            --no-progress 2>>"${LOG_FILE}" || true

        log "INFO" "S3 upload successful: ${s3_path}"
    else
        log "ERROR" "S3 upload failed for: ${backup_file}"
        BACKUP_STATUS=1
    fi
}

# ---- Rotation ---------------------------------------------------
rotate_old_backups() {
    local db_name="$1"
    log "INFO" "Rotating backups older than ${BACKUP_RETENTION_DAYS} days for: ${db_name}"

    local deleted_count=0
    while IFS= read -r -d '' old_file; do
        rm -f "${old_file}"
        log "INFO" "Deleted old backup: ${old_file}"
        ((deleted_count++)) || true
    done < <(find "${BACKUP_DIR}" \
        -name "${db_name}_*.sql.gz" \
        -mtime +"${BACKUP_RETENTION_DAYS}" \
        -print0 2>/dev/null)

    # Also clean up old meta files
    find "${BACKUP_DIR}" \
        -name "${db_name}_*.meta.json" \
        -mtime +"${BACKUP_RETENTION_DAYS}" \
        -delete 2>/dev/null || true

    log "INFO" "Rotation complete: deleted ${deleted_count} old backup(s) for ${db_name}"
}

# ---- Summary Report ---------------------------------------------
print_summary() {
    local databases_backed_up=("$@")
    local summary_status="SUCCESS"
    [[ "${BACKUP_STATUS}" -eq 1 ]] && summary_status="PARTIAL_FAILURE"
    [[ "${BACKUP_STATUS}" -eq 2 ]] && summary_status="FAILURE"

    log "INFO" "=========================================="
    log "INFO" "Backup Summary"
    log "INFO" "  Status: ${summary_status}"
    log "INFO" "  Databases processed: ${#databases_backed_up[@]}"
    log "INFO" "  Backup directory: ${BACKUP_DIR}"
    log "INFO" "  S3 upload: ${S3_UPLOAD}"
    log "INFO" "  Retention: ${BACKUP_RETENTION_DAYS} days"
    log "INFO" "  Timestamp: ${TIMESTAMP}"
    log "INFO" "=========================================="
}

# ---- Main Execution ---------------------------------------------

main() {
    mkdir -p "${LOG_DIR}" 2>/dev/null || true
    log "INFO" "DX NetOps MySQL Backup Script v${SCRIPT_VERSION} starting"

    check_dependencies
    preflight_check

    # Determine which databases to back up
    local databases_to_backup
    if [[ -n "${DB_NAME}" ]]; then
        databases_to_backup="${DB_NAME}"
        log "INFO" "Single database mode: ${DB_NAME}"
    else
        databases_to_backup="${MYSQL_DATABASES}"
        log "INFO" "Multi-database mode: ${databases_to_backup}"
    fi

    local backed_up=()

    # Back up each database
    for db in ${databases_to_backup}; do
        log "INFO" "--- Processing database: ${db} ---"
        if backup_database "${db}"; then
            rotate_old_backups "${db}"
            backed_up+=("${db}")
        else
            log "ERROR" "Backup failed for: ${db} — continuing with remaining databases"
        fi
    done

    print_summary "${backed_up[@]}"

    exit "${BACKUP_STATUS}"
}

main "$@"
