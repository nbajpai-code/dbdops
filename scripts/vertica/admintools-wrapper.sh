#!/usr/bin/env bash
# =============================================================================
# scripts/vertica/admintools-wrapper.sh
# Wrapper for common Vertica admintools operations with logging and safety checks.
# Usage: ./admintools-wrapper.sh <command> [options]
# Commands: start, stop, status, restart, backup, node-status
# =============================================================================
set -euo pipefail

ADMINTOOLS="/opt/vertica/bin/admintools"
VSQL="/opt/vertica/bin/vsql"
DB_NAME="${VERTICA_DB:-netops_flow}"
LOG_FILE="/var/log/vertica/admintools-wrapper.log"
DRY_RUN="${DRY_RUN:-false}"

mkdir -p "$(dirname "$LOG_FILE")"

log() {
  local level="$1"; shift
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] [${level}] $*" | tee -a "$LOG_FILE"
}

run_admintools() {
  log "INFO" "Running: admintools $*"
  if [[ "$DRY_RUN" == "true" ]]; then
    log "INFO" "[DRY-RUN] Would execute: $ADMINTOOLS $*"
    return 0
  fi
  $ADMINTOOLS "$@"
}

assert_dbadmin() {
  if [[ "$(whoami)" != "dbadmin" ]]; then
    log "ERROR" "This script must be run as dbadmin user. Current: $(whoami)"
    exit 1
  fi
}

usage() {
  cat <<EOF
Usage: $0 <command> [options]

Commands:
  start           Start the Vertica database
  stop            Stop the Vertica database gracefully
  restart         Stop then start the database
  status          Show database and node status
  node-status     Show detailed node state
  list-dbs        List all databases
  backup          Trigger a Vertica backup (requires vbr.ini)
  connect-test    Test a vsql connection

Options:
  --db <name>     Database name (default: ${DB_NAME})
  --dry-run       Show commands without executing

Examples:
  $0 status
  $0 start --db netops_flow
  $0 backup
EOF
  exit 0
}

# ── Parse arguments ───────────────────────────────────────────────────────────
COMMAND="${1:-help}"
shift || true

while [[ $# -gt 0 ]]; do
  case "$1" in
    --db)      DB_NAME="$2"; shift 2 ;;
    --dry-run) DRY_RUN=true; shift ;;
    --help|-h) usage ;;
    *) log "WARN" "Unknown flag: $1"; shift ;;
  esac
done

assert_dbadmin

case "$COMMAND" in
  start)
    log "INFO" "Starting Vertica database: ${DB_NAME}"
    run_admintools -t start_db --database="${DB_NAME}"
    log "INFO" "Database started successfully."
    ;;

  stop)
    log "WARN" "Stopping Vertica database: ${DB_NAME}"
    read -rp "Confirm stop ${DB_NAME}? (yes/no): " CONFIRM
    [[ "$CONFIRM" != "yes" ]] && { log "INFO" "Stop cancelled."; exit 0; }
    run_admintools -t stop_db --database="${DB_NAME}"
    log "INFO" "Database stopped."
    ;;

  restart)
    log "INFO" "Restarting Vertica database: ${DB_NAME}"
    run_admintools -t stop_db  --database="${DB_NAME}"
    sleep 5
    run_admintools -t start_db --database="${DB_NAME}"
    log "INFO" "Database restarted."
    ;;

  status)
    log "INFO" "Database status for: ${DB_NAME}"
    run_admintools -t show_active_db
    $VSQL -d "$DB_NAME" -c "
      SELECT node_name, node_state, node_address
      FROM nodes ORDER BY node_name;"
    ;;

  node-status)
    log "INFO" "Node status:"
    run_admintools -t node_state --database="${DB_NAME}"
    ;;

  list-dbs)
    run_admintools -t list_db
    ;;

  backup)
    VBR_CONFIG="${VBR_CONFIG:-/opt/vertica/config/vbr.ini}"
    if [[ ! -f "$VBR_CONFIG" ]]; then
      log "ERROR" "vbr.ini not found at ${VBR_CONFIG}. Create it first."
      exit 1
    fi
    log "INFO" "Starting Vertica backup using ${VBR_CONFIG}..."
    /opt/vertica/bin/vbr.py --task backup --config "$VBR_CONFIG"
    log "INFO" "Backup complete."
    ;;

  connect-test)
    log "INFO" "Testing vsql connection to ${DB_NAME}..."
    $VSQL -d "$DB_NAME" -c "SELECT node_name, node_state FROM nodes;"
    log "INFO" "Connection successful."
    ;;

  help|--help|-h)
    usage
    ;;

  *)
    log "ERROR" "Unknown command: ${COMMAND}"
    usage
    ;;
esac
