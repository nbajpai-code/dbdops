#!/usr/bin/env bash
# =============================================================================
# scripts/vertica/health-check.sh — DX NetOps Vertica Cluster Health Check
# Usage: ./health-check.sh [--host localhost] [--db netops_flow]
# =============================================================================
set -euo pipefail

VSQL_HOST="${VERTICA_HOST:-localhost}"
VSQL_PORT="${VERTICA_PORT:-5433}"
VSQL_DB="${VERTICA_DB:-netops_flow}"
VSQL_USER="${VERTICA_USER:-dbadmin}"
OUTPUT_FORMAT="${OUTPUT_FORMAT:-json}"  # json or text
EXIT_ON_CRITICAL=true

VSQL="/opt/vertica/bin/vsql"

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" >&2; }
vsql_query() { $VSQL -h "$VSQL_HOST" -p "$VSQL_PORT" -d "$VSQL_DB" -U "$VSQL_USER" -t -c "$1" 2>/dev/null; }

log "Starting Vertica health check on ${VSQL_HOST}:${VSQL_PORT}/${VSQL_DB}"

# ── Check connectivity ────────────────────────────────────────────────────────
if ! vsql_query "SELECT 1" > /dev/null 2>&1; then
  echo '{"status":"critical","message":"Cannot connect to Vertica"}'
  [[ "$EXIT_ON_CRITICAL" == "true" ]] && exit 1
fi

# ── Node states ──────────────────────────────────────────────────────────────
NODE_STATUS=$(vsql_query "
  SELECT node_name || ':' || node_state
  FROM nodes
  ORDER BY node_name;")

DOWN_NODES=$(echo "$NODE_STATUS" | grep -v "UP" | grep -v "^$" || true)
NODE_COUNT=$(echo "$NODE_STATUS" | grep -c "UP" || true)

# ── K-safety ─────────────────────────────────────────────────────────────────
KSAFE=$(vsql_query "SELECT current_fault_tolerance FROM fault_tolerance_status;" | xargs)
DESIGN_KSAFE=$(vsql_query "SELECT designed_fault_tolerance FROM fault_tolerance_status;" | xargs)

# ── Active sessions ───────────────────────────────────────────────────────────
ACTIVE_SESSIONS=$(vsql_query "SELECT COUNT(*) FROM sessions WHERE current_statement IS NOT NULL;" | xargs)

# ── Disk space ────────────────────────────────────────────────────────────────
DISK_USAGE=$(vsql_query "
  SELECT node_name || ':' ||
    ROUND(storage_usage / 1073741824.0, 1) || 'GB_used/' ||
    ROUND((storage_usage + disk_space_free_bytes) / 1073741824.0, 1) || 'GB_total'
  FROM disk_storage
  WHERE storage_usage IS NOT NULL
  ORDER BY node_name;" | tr -d ' ')

# ── DX NetOps specific: Flow ingestion ────────────────────────────────────────
FLOW_INGESTION=$(vsql_query "
  SELECT COUNT(*) FROM network_flows
  WHERE flow_time > NOW() - INTERVAL '5 minutes';" 2>/dev/null | xargs || echo "N/A")

METRICS_LATENCY=$(vsql_query "
  SELECT ROUND(EXTRACT(EPOCH FROM (NOW() - MAX(metric_time))), 0) || 's'
  FROM device_metrics;" 2>/dev/null | xargs || echo "N/A")

# ── Determine overall status ──────────────────────────────────────────────────
OVERALL_STATUS="healthy"
MESSAGES=()

if [[ -n "$DOWN_NODES" ]]; then
  OVERALL_STATUS="critical"
  MESSAGES+=("DOWN nodes detected: ${DOWN_NODES}")
fi

if [[ "${KSAFE:-0}" -lt "${DESIGN_KSAFE:-1}" ]]; then
  OVERALL_STATUS="warning"
  MESSAGES+=("K-safety degraded: current=${KSAFE} design=${DESIGN_KSAFE}")
fi

# ── Output ────────────────────────────────────────────────────────────────────
if [[ "$OUTPUT_FORMAT" == "json" ]]; then
  cat <<EOF
{
  "status": "${OVERALL_STATUS}",
  "host": "${VSQL_HOST}",
  "database": "${VSQL_DB}",
  "timestamp": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "nodes": {
    "up_count": ${NODE_COUNT},
    "down_nodes": "${DOWN_NODES:-none}"
  },
  "ksafety": {
    "current": "${KSAFE}",
    "designed": "${DESIGN_KSAFE}"
  },
  "active_sessions": ${ACTIVE_SESSIONS:-0},
  "dx_netops": {
    "flows_last_5min": "${FLOW_INGESTION}",
    "metrics_staleness": "${METRICS_LATENCY}"
  },
  "messages": [$(printf '"%s",' "${MESSAGES[@]:-}" | sed 's/,$//')]
}
EOF
else
  echo "=== Vertica Health Check: ${VSQL_HOST}/${VSQL_DB} ==="
  echo "Status: ${OVERALL_STATUS}"
  echo "Nodes UP: ${NODE_COUNT}"
  echo "K-safety: ${KSAFE} (designed: ${DESIGN_KSAFE})"
  echo "Active sessions: ${ACTIVE_SESSIONS}"
  echo "Flows (last 5min): ${FLOW_INGESTION}"
  echo "Metrics staleness: ${METRICS_LATENCY}"
  echo "Disk: ${DISK_USAGE}"
  [[ ${#MESSAGES[@]} -gt 0 ]] && echo "Issues: ${MESSAGES[*]}"
fi

[[ "$OVERALL_STATUS" == "critical" && "$EXIT_ON_CRITICAL" == "true" ]] && exit 1
exit 0
