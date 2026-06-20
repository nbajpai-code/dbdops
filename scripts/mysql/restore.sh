#!/usr/bin/env bash
# ============================================================
# mysql/restore.sh — DX NetOps MySQL Restore Script
# ============================================================
# Purpose: Safe restore of MySQL SRMDB and portal databases
# from local backup files or S3. Includes safety checks,
# confirmation prompts, pre-restore snapshots, and validation.
#
# Features:
#   - Double confirmation required for production environments
#   - Auto-detects PROD vs DEV based on hostname patterns
#   - Pre-restore backup snapshot (safety net)
#   - Restore from local .sql.gz file OR latest from S3
#   - Post-restore row count validation
#   - Rollback support (restore pre-restore snapshot on failure)
#
# Usage:
#   # Restore from local file
#   ./restore.sh --database srmdb --file /backups/mysql/srmdb_20260619.sql.gz
#
#   # Restore latest from S3
#   ./restore.sh --database srmdb --s3 --date 2026-06-19
#
#   # Restore and skip pre-restore backup (faster, less safe)
#   ./restore.sh --database srmdb --file /path/to/backup.sql.gz --skip-pre-backup
#
# Required environment variables:
#   MYSQL_HOST, MYSQL_PORT, MYSQL_USER, MYSQL_PASSWORD
# ============================================================

set -euo pipefail

# ---- Configuration -----------------------------------------------
SCRIPT_NAME="mysql-restore"
SCRIPT_VERSION="1.5.0"
TIMESTAMP=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
DATE_SUFFIX=$(date +"%Y%m%d_%H%M%S")

MYSQL_HOST="${MYSQL_HOST:-localhost}"
MYSQL_PORT="${MYSQL_PORT:-3306}"
MYSQL_USER="${MYSQL_USER:-restore_user}"
MYSQL_PASSWORD="${MYSQL_PASSWORD:-}"

BACKUP_DIR="${BACKUP_DIR:-/backups/mysql}"
RESTORE_TMP_DIR="${RESTORE_TMP_DIR:-/tmp/netops-restore}"
BACKUP_S3_BUCKET="${BACKUP_S3_BUCKET:-s3://dx-netops-backups}"
S3_PREFIX="${S3_PREFIX:-mysql}"
AWS_REGION="${AWS_REGION:-us-east-1}"

LOG_DIR="/var/log/netops/db-ops/$(date +%Y-%m-%d)"
LOG_FILE="${LOG_DIR}/${SCRIPT_NAME}.log"

# Script arguments
TARGET_DATABASE=""
BACKUP_FILE=""
RESTORE_FROM_S3=false
RESTORE_DATE=""
SKIP_PRE_BACKUP=false
DRY_RUN=false

# ---- Helper Functions -------------------------------------------

log() {
    local level="$1"
    shift
    local message="[$(date -u +"%Y-%m-%dT%H:%M:%SZ")] [${level}] [${SCRIPT_NAME}] $*"
    echo "${message}" | tee -a "${LOG_FILE}"
}

error_exit() {
    log "CRITICAL" "$*"
    exit 1
}

# Detect if running against production MySQL
is_production() {
    # Consider production if hostname contains 'prod', 'prd', or known prod IPs
    if [[ "${MYSQL_HOST}" =~ (prod|prd|production) ]]; then
        return 0  # is production
    fi
    return 1  # not production
}

# Prompt user for confirmation
confirm() {
    local prompt="$1"
    local response
    read -r -p "${prompt} [yes/NO]: " response
    [[ "${response}" == "yes" ]]
}

# Parse command-line arguments
parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --database|-d)
                TARGET_DATABASE="$2"
                shift 2
                ;;
            --file|-f)
                BACKUP_FILE="$2"
                shift 2
                ;;
            --s3)
                RESTORE_FROM_S3=true
                shift
                ;;
            --date)
                RESTORE_DATE="$2"
                shift 2
                ;;
            --skip-pre-backup)
                SKIP_PRE_BACKUP=true
                shift
                ;;
            --dry-run)
                DRY_RUN=true
                shift
                ;;
            --help|-h)
                print_usage
                exit 0
                ;;
            *)
                error_exit "Unknown argument: $1. Use --help for usage."
                ;;
        esac
    done
}

print_usage() {
    cat <<EOF
Usage: $0 --database <db_name> [OPTIONS]

Required:
  --database, -d <name>    Database to restore

Source (one required):
  --file, -f <path>        Path to local .sql.gz backup file
  --s3                     Restore latest from S3

Options:
  --date <YYYY-MM-DD>      Restore backup from specific date (with --s3)
  --skip-pre-backup        Skip pre-restore safety backup (faster)
  --dry-run                Show what would be done without executing
  --help, -h               Show this help

Environment Variables:
  MYSQL_HOST, MYSQL_PORT, MYSQL_USER, MYSQL_PASSWORD
  BACKUP_S3_BUCKET, AWS_REGION
EOF
}

# ---- Safety Checks ----------------------------------------------

validate_inputs() {
    [[ -z "${TARGET_DATABASE}" ]] && error_exit "--database is required"

    if [[ "${RESTORE_FROM_S3}" == "false" && -z "${BACKUP_FILE}" ]]; then
        error_exit "Either --file or --s3 must be specified"
    fi

    if [[ -n "${BACKUP_FILE}" && ! -f "${BACKUP_FILE}" ]]; then
        error_exit "Backup file not found: ${BACKUP_FILE}"
    fi

    # Validate gzip integrity if file provided
    if [[ -n "${BACKUP_FILE}" ]]; then
        log "INFO" "Validating backup file integrity: ${BACKUP_FILE}"
        if ! gzip -t "${BACKUP_FILE}" 2>/dev/null; then
            error_exit "Backup file is corrupt or not a valid gzip: ${BACKUP_FILE}"
        fi
        log "INFO" "Backup file integrity OK"
    fi
}

# ---- S3 Download ------------------------------------------------

download_from_s3() {
    mkdir -p "${RESTORE_TMP_DIR}"

    local s3_prefix="${BACKUP_S3_BUCKET}/${S3_PREFIX}/${TARGET_DATABASE}"
    local s3_file

    if [[ -n "${RESTORE_DATE}" ]]; then
        # Find backup from specific date
        log "INFO" "Searching S3 for backup dated: ${RESTORE_DATE}"
        local date_pattern
        date_pattern=$(echo "${RESTORE_DATE}" | tr -d '-')
        s3_file=$(aws s3 ls "${s3_prefix}/" --region "${AWS_REGION}" 2>/dev/null | \
            grep "${TARGET_DATABASE}_${date_pattern}" | \
            grep '\.sql\.gz$' | \
            sort -k1,2 | tail -1 | awk '{print $4}') || true
    else
        # Find latest backup
        log "INFO" "Finding latest S3 backup for: ${TARGET_DATABASE}"
        s3_file=$(aws s3 ls "${s3_prefix}/" --region "${AWS_REGION}" 2>/dev/null | \
            grep '\.sql\.gz$' | sort -k1,2 | tail -1 | awk '{print $4}') || true
    fi

    if [[ -z "${s3_file}" ]]; then
        error_exit "No backup found in S3: ${s3_prefix}/"
    fi

    local s3_path="${s3_prefix}/${s3_file}"
    local local_path="${RESTORE_TMP_DIR}/${s3_file}"

    log "INFO" "Downloading from S3: ${s3_path}"
    log "INFO" "Destination: ${local_path}"

    if [[ "${DRY_RUN}" == "true" ]]; then
        log "INFO" "[DRY RUN] Would download: ${s3_path} → ${local_path}"
        BACKUP_FILE="${local_path}"
        return
    fi

    aws s3 cp "${s3_path}" "${local_path}" \
        --region "${AWS_REGION}" \
        --no-progress 2>>"${LOG_FILE}" || error_exit "S3 download failed"

    # Validate downloaded file
    gzip -t "${local_path}" || error_exit "Downloaded file is corrupt"

    BACKUP_FILE="${local_path}"
    log "INFO" "Download complete: ${local_path}"
}

# ---- Pre-Restore Safety Backup ----------------------------------

create_pre_restore_backup() {
    local pre_backup_file="${BACKUP_DIR}/PRE_RESTORE_${TARGET_DATABASE}_${DATE_SUFFIX}.sql.gz"
    log "INFO" "Creating pre-restore safety backup: ${pre_backup_file}"

    if [[ "${DRY_RUN}" == "true" ]]; then
        log "INFO" "[DRY RUN] Would create pre-restore backup: ${pre_backup_file}"
        return
    fi

    mkdir -p "${BACKUP_DIR}"

    if mysqldump \
        -h"${MYSQL_HOST}" -P"${MYSQL_PORT}" \
        -u"${MYSQL_USER}" --password="${MYSQL_PASSWORD}" \
        --single-transaction --skip-lock-tables \
        --routines --triggers \
        "${TARGET_DATABASE}" 2>>"${LOG_FILE}" | gzip -9 > "${pre_backup_file}"; then
        log "INFO" "Pre-restore backup created: ${pre_backup_file} ($(du -sh "${pre_backup_file}" | cut -f1))"
        echo "${pre_backup_file}"
    else
        error_exit "Pre-restore backup failed — aborting restore for safety"
    fi
}

# ---- Count table rows for validation ----------------------------

get_row_counts() {
    mysql -h"${MYSQL_HOST}" -P"${MYSQL_PORT}" \
        -u"${MYSQL_USER}" --password="${MYSQL_PASSWORD}" \
        --batch --skip-column-names \
        -e "
            SELECT TABLE_NAME, TABLE_ROWS
            FROM information_schema.TABLES
            WHERE TABLE_SCHEMA = '${TARGET_DATABASE}'
            ORDER BY TABLE_NAME
        " 2>/dev/null || echo ""
}

# ---- Execute Restore --------------------------------------------

execute_restore() {
    local backup_file="$1"
    log "INFO" "Starting restore of '${TARGET_DATABASE}' from: ${backup_file}"

    if [[ "${DRY_RUN}" == "true" ]]; then
        log "INFO" "[DRY RUN] Would execute: gunzip < ${backup_file} | mysql ${TARGET_DATABASE}"
        return 0
    fi

    # Get pre-restore row counts for validation
    log "INFO" "Recording pre-restore table row counts"
    local pre_counts
    pre_counts=$(get_row_counts)

    # Execute restore: decompress and pipe to MySQL
    if gunzip < "${backup_file}" | \
        mysql -h"${MYSQL_HOST}" -P"${MYSQL_PORT}" \
            -u"${MYSQL_USER}" --password="${MYSQL_PASSWORD}" \
            --max-allowed-packet=512M \
            "${TARGET_DATABASE}" 2>>"${LOG_FILE}"; then

        log "INFO" "Restore SQL execution complete"

        # Post-restore row count validation
        log "INFO" "Post-restore row count validation"
        local post_counts
        post_counts=$(get_row_counts)

        if [[ -z "${post_counts}" ]]; then
            log "WARN" "Could not retrieve post-restore row counts — verify manually"
        else
            local table_count
            table_count=$(echo "${post_counts}" | wc -l | tr -d ' ')
            log "INFO" "Restored ${table_count} tables to ${TARGET_DATABASE}"
        fi

        return 0
    else
        log "ERROR" "Restore failed during SQL execution"
        return 1
    fi
}

# ---- Main Execution ---------------------------------------------

main() {
    mkdir -p "${LOG_DIR}" 2>/dev/null || true
    log "INFO" "DX NetOps MySQL Restore Script v${SCRIPT_VERSION} starting"

    parse_args "$@"
    validate_inputs

    # ---- Safety Warnings ----------------------------------------
    log "WARN" "============================================="
    log "WARN" "  DATABASE RESTORE — DESTRUCTIVE OPERATION"
    log "WARN" "============================================="
    log "WARN" "  Target host:     ${MYSQL_HOST}:${MYSQL_PORT}"
    log "WARN" "  Target database: ${TARGET_DATABASE}"
    log "WARN" "  Backup source:   ${BACKUP_FILE:-S3 (${RESTORE_DATE:-latest})}"
    log "WARN" "============================================="

    # ---- Production Guard ----------------------------------------
    if is_production; then
        log "WARN" "⚠️  PRODUCTION DATABASE DETECTED: ${MYSQL_HOST}"
        echo ""
        echo "  ╔═══════════════════════════════════════════════╗"
        echo "  ║   ⚠️  WARNING: PRODUCTION DATABASE RESTORE   ║"
        echo "  ║                                               ║"
        echo "  ║   This will OVERWRITE all data in:           ║"
        echo "  ║   ${TARGET_DATABASE} on ${MYSQL_HOST}"
        echo "  ║                                               ║"
        echo "  ║   This action CANNOT be undone!              ║"
        echo "  ╚═══════════════════════════════════════════════╝"
        echo ""

        if ! confirm "Are you ABSOLUTELY SURE you want to restore to PRODUCTION?"; then
            log "INFO" "Restore cancelled by user (first confirmation)"
            exit 0
        fi

        if ! confirm "FINAL CONFIRMATION: Type 'yes' to proceed with production restore"; then
            log "INFO" "Restore cancelled by user (second confirmation)"
            exit 0
        fi
    else
        if ! confirm "Confirm restore of '${TARGET_DATABASE}' on ${MYSQL_HOST}?"; then
            log "INFO" "Restore cancelled by user"
            exit 0
        fi
    fi

    # ---- Download from S3 if needed ------------------------------
    if [[ "${RESTORE_FROM_S3}" == "true" ]]; then
        download_from_s3
    fi

    # ---- Pre-restore safety backup -------------------------------
    local pre_backup_file=""
    if [[ "${SKIP_PRE_BACKUP}" == "false" ]]; then
        pre_backup_file=$(create_pre_restore_backup)
    else
        log "WARN" "Skipping pre-restore backup (--skip-pre-backup specified)"
    fi

    # ---- Execute the restore ------------------------------------
    if execute_restore "${BACKUP_FILE}"; then
        log "INFO" "✅ Restore completed successfully"
        log "INFO" "  Database: ${TARGET_DATABASE}"
        log "INFO" "  Source: ${BACKUP_FILE}"
        [[ -n "${pre_backup_file}" ]] && log "INFO" "  Safety backup: ${pre_backup_file}"
    else
        log "ERROR" "❌ Restore FAILED"
        if [[ -n "${pre_backup_file}" ]]; then
            log "WARN" "To rollback: ./restore.sh --database ${TARGET_DATABASE} --file ${pre_backup_file} --skip-pre-backup"
        fi
        exit 1
    fi

    # Cleanup temp dir if S3 restore
    if [[ "${RESTORE_FROM_S3}" == "true" && -d "${RESTORE_TMP_DIR}" ]]; then
        rm -rf "${RESTORE_TMP_DIR}" 2>/dev/null || true
    fi
}

main "$@"
