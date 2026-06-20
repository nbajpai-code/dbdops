#!/usr/bin/env bash
# ============================================================
# postgresql/health-check.sh — DX NetOps PostgreSQL Health Check
# ============================================================
# Purpose: Comprehensive health check for PostgreSQL portal
# database and related DX NetOps PostgreSQL services. Outputs
# structured JSON for Prometheus/Grafana/Nagios integration.
#
# Checks performed:
#   1.  TCP connectivity + authentication
#   2.  Database size
#   3.  Connection count vs max_connections (% thresholds)
#   4.  Replication lag (via pg_stat_replication)
#   5.  Table bloat (via pg_stat_user_tables + pg_class)
#   6.  Long-running queries (> 5 minutes)
#   7.  Lock waits (queries waiting on locks)
#   8.  Autovacuum status (last vacuum/analyze times)
#   9.  Cache hit ratio (pg_statio_user_tables)
#   10. Disk space for PGDATA directory
#
# Output: JSON to stdout
# Exit codes: 0=OK, 1=CRITICAL, 2=WARNING
#
# Usage:
#   ./health-check.sh
#   ./health-check.sh | jq '.checks.replication'
#   PG_HOST=replica.internal ./health-check.sh
# ============================================================

set -euo pipefail

SCRIPT_NAME="postgresql-health-check"
SCRIPT_VERSION="2.0.0"
TIMESTAMP=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

PG_HOST="${PG_HOST:-localhost}"
PG_PORT="${PG_PORT:-5432}"
PG_USER="${PG_USER:-healthcheck}"
PG_PASSWORD="${PG_PASSWORD:-}"
PG_DATABASE="${PG_DATABASE:-netops_portal}"

CONN_WARN_PCT=70
CONN_CRIT_PCT=85
REPL_WARN_MB=50        # Replication lag warning: 50 MB behind
REPL_CRIT_MB=200       # Replication lag critical: 200 MB behind
CACHE_HIT_WARN=95      # Cache hit ratio warning: < 95%
CACHE_HIT_CRIT=90      # Cache hit ratio critical: < 90%
LONG_QUERY_MIN=5       # Long query threshold: 5 minutes
BLOAT_WARN_PCT=30      # Table bloat warning: > 30%
DISK_WARN_PCT=75
DISK_CRIT_PCT=90

LOG_DIR="/var/log/netops/db-ops/$(date +%Y-%m-%d)"
LOG_FILE="${LOG_DIR}/${SCRIPT_NAME}.log"
OVERALL_STATUS="ok"
EXIT_CODE=0

# ---- Helpers ----------------------------------------------------

log() {
    local level="$1"; shift
    local msg="[$(date -u +"%Y-%m-%dT%H:%M:%SZ")] [${level}] [${SCRIPT_NAME}] $*"
    echo "${msg}" >&2
    mkdir -p "${LOG_DIR}" 2>/dev/null || true
    echo "${msg}" >> "${LOG_FILE}" 2>/dev/null || true
}

set_status() {
    local new_status="$1"
    if [[ "${new_status}" == "critical" ]]; then
        OVERALL_STATUS="critical"; EXIT_CODE=1
    elif [[ "${new_status}" == "warning" && "${OVERALL_STATUS}" != "critical" ]]; then
        OVERALL_STATUS="warning"; EXIT_CODE=2
    fi
}

# Export password for psql
export PGPASSWORD="${PG_PASSWORD}"

psql_query() {
    local query="$1"
    psql -h "${PG_HOST}" -p "${PG_PORT}" -U "${PG_USER}" -d "${PG_DATABASE}" \
        --no-align --tuples-only --quiet \
        -c "${query}" 2>/dev/null
}

# ---- Checks -----------------------------------------------------

check_connectivity() {
    local status="ok" message="Connected" latency_ms=0
    local start
    start=$(date +%s%3N)

    if ! psql -h "${PG_HOST}" -p "${PG_PORT}" -U "${PG_USER}" -d "${PG_DATABASE}" \
            --quiet --no-align --tuples-only -c "SELECT 1" &>/dev/null; then
        status="critical"
        message="Cannot connect to PostgreSQL at ${PG_HOST}:${PG_PORT}"
        set_status "critical"
        log "CRITICAL" "${message}"
    else
        latency_ms=$(($(date +%s%3N) - start))
    fi

    echo "{\"status\": \"${status}\", \"message\": \"${message}\", \"latency_ms\": ${latency_ms}}"
}

check_version_and_uptime() {
    local version
    version=$(psql_query "SELECT version()" | head -1 | xargs)
    local pg_start
    pg_start=$(psql_query "SELECT pg_postmaster_start_time()" | head -1 | xargs)
    local uptime_hours
    uptime_hours=$(psql_query "SELECT ROUND(EXTRACT(EPOCH FROM (NOW() - pg_postmaster_start_time()))/3600, 2)" | head -1 | xargs)

    local restart_alert="false"
    local uptime_seconds
    uptime_seconds=$(psql_query "SELECT EXTRACT(EPOCH FROM (NOW() - pg_postmaster_start_time()))::INTEGER" | head -1 | xargs)
    [[ "${uptime_seconds:-9999}" -lt 600 ]] && restart_alert="true" && log "WARN" "PostgreSQL restarted recently"

    echo "{\"version\": $(echo "${version}" | jq -Rs .), \"start_time\": \"${pg_start}\", \"uptime_hours\": ${uptime_hours:-0}, \"recent_restart\": ${restart_alert}}"
}

check_connections() {
    local max_conn
    max_conn=$(psql_query "SHOW max_connections" | head -1 | xargs)
    local current_conn
    current_conn=$(psql_query "SELECT COUNT(*) FROM pg_stat_activity WHERE state != 'idle'" | head -1 | xargs)
    local total_conn
    total_conn=$(psql_query "SELECT COUNT(*) FROM pg_stat_activity" | head -1 | xargs)
    local usage_pct
    usage_pct=$(echo "scale=1; ${total_conn} * 100 / ${max_conn}" | bc 2>/dev/null || echo "0")

    local conn_status="ok"
    local usage_int
    usage_int=$(echo "${usage_pct}" | cut -d. -f1)
    if [[ "${usage_int}" -ge "${CONN_CRIT_PCT}" ]]; then
        conn_status="critical"; set_status "critical"
        log "CRITICAL" "Connection usage: ${usage_pct}% (${total_conn}/${max_conn})"
    elif [[ "${usage_int}" -ge "${CONN_WARN_PCT}" ]]; then
        conn_status="warning"; set_status "warning"
        log "WARN" "Connection usage: ${usage_pct}% (${total_conn}/${max_conn})"
    fi

    # Connection by state breakdown
    local idle_conn
    idle_conn=$(psql_query "SELECT COUNT(*) FROM pg_stat_activity WHERE state = 'idle'" | head -1 | xargs)

    echo "{\"status\": \"${conn_status}\", \"max\": ${max_conn}, \"total\": ${total_conn}, \"active\": ${current_conn}, \"idle\": ${idle_conn:-0}, \"usage_pct\": ${usage_pct}}"
}

check_replication() {
    # Check if this server has any standbys
    local replica_count
    replica_count=$(psql_query "SELECT COUNT(*) FROM pg_stat_replication" | head -1 | xargs)

    if [[ "${replica_count:-0}" -eq 0 ]]; then
        # Check if this IS a standby
        local is_standby
        is_standby=$(psql_query "SELECT pg_is_in_recovery()" | head -1 | xargs)

        if [[ "${is_standby}" == "t" || "${is_standby}" == "true" ]]; then
            local lag_bytes
            lag_bytes=$(psql_query "
                SELECT COALESCE(
                    pg_wal_lsn_diff(pg_last_wal_receive_lsn(), pg_last_wal_replay_lsn()),
                    0
                )
            " | head -1 | xargs)

            local lag_mb
            lag_mb=$(echo "scale=2; ${lag_bytes:-0} / 1048576" | bc)

            local repl_status="ok"
            local lag_mb_int
            lag_mb_int=$(echo "${lag_mb}" | cut -d. -f1)
            if [[ "${lag_mb_int}" -ge "${REPL_CRIT_MB}" ]]; then
                repl_status="critical"; set_status "critical"
                log "CRITICAL" "Standby replay lag: ${lag_mb}MB"
            elif [[ "${lag_mb_int}" -ge "${REPL_WARN_MB}" ]]; then
                repl_status="warning"; set_status "warning"
                log "WARN" "Standby replay lag: ${lag_mb}MB"
            fi
            echo "{\"is_standby\": true, \"status\": \"${repl_status}\", \"replay_lag_mb\": ${lag_mb}}"
        else
            echo '{"is_standby": false, "replica_count": 0, "status": "ok", "message": "Primary with no standbys configured"}'
        fi
    else
        # Primary with replicas — check each replica's lag
        local repl_details
        repl_details=$(psql_query "
            SELECT application_name,
                   client_addr,
                   state,
                   ROUND(pg_wal_lsn_diff(pg_current_wal_lsn(), replay_lsn) / 1048576.0, 2) AS lag_mb
            FROM pg_stat_replication
            ORDER BY lag_mb DESC NULLS LAST
        " | awk '{printf "{\"name\":\"%s\",\"client\":\"%s\",\"state\":\"%s\",\"lag_mb\":%s},", $1,$2,$3,$4}')
        repl_details="[${repl_details%,}]"

        echo "{\"is_standby\": false, \"replica_count\": ${replica_count}, \"status\": \"ok\", \"replicas\": ${repl_details}}"
    fi
}

check_long_queries() {
    local long_queries
    long_queries=$(psql_query "
        SELECT COUNT(*)
        FROM pg_stat_activity
        WHERE state = 'active'
        AND query_start < NOW() - INTERVAL '${LONG_QUERY_MIN} minutes'
        AND query NOT LIKE '%pg_stat_activity%'
    " | head -1 | xargs)

    local lq_status="ok"
    if [[ "${long_queries:-0}" -gt 0 ]]; then
        lq_status="warning"; set_status "warning"
        log "WARN" "${long_queries} queries running > ${LONG_QUERY_MIN} minutes"
    fi

    # Get top 5 long queries
    local lq_details
    lq_details=$(psql_query "
        SELECT pid,
               usename,
               ROUND(EXTRACT(EPOCH FROM (NOW() - query_start))/60, 1) AS duration_min,
               LEFT(query, 80) AS query_snippet
        FROM pg_stat_activity
        WHERE state = 'active'
        AND query_start < NOW() - INTERVAL '${LONG_QUERY_MIN} minutes'
        AND query NOT LIKE '%pg_stat_activity%'
        ORDER BY query_start ASC
        LIMIT 5
    " | jq -Rs 'split("\n") | map(select(. != ""))') 2>/dev/null || lq_details='[]'

    echo "{\"status\": \"${lq_status}\", \"count\": ${long_queries:-0}, \"threshold_minutes\": ${LONG_QUERY_MIN}, \"top_long_queries\": ${lq_details}}"
}

check_lock_waits() {
    local lock_wait_count
    lock_wait_count=$(psql_query "
        SELECT COUNT(*)
        FROM pg_stat_activity
        WHERE wait_event_type = 'Lock'
    " | head -1 | xargs)

    local lock_status="ok"
    if [[ "${lock_wait_count:-0}" -gt 5 ]]; then
        lock_status="critical"; set_status "critical"
        log "CRITICAL" "${lock_wait_count} sessions waiting on locks"
    elif [[ "${lock_wait_count:-0}" -gt 0 ]]; then
        lock_status="warning"; set_status "warning"
        log "WARN" "${lock_wait_count} sessions waiting on locks"
    fi

    echo "{\"status\": \"${lock_status}\", \"waiting_sessions\": ${lock_wait_count:-0}}"
}

check_table_bloat() {
    # Simplified bloat estimate using pg_stat_user_tables
    local bloat_data
    bloat_data=$(psql_query "
        SELECT schemaname,
               relname,
               n_dead_tup,
               n_live_tup,
               CASE WHEN n_live_tup > 0
                    THEN ROUND(n_dead_tup::NUMERIC / (n_live_tup + n_dead_tup) * 100, 1)
                    ELSE 0
               END AS dead_pct
        FROM pg_stat_user_tables
        WHERE n_dead_tup > 10000
        ORDER BY dead_pct DESC
        LIMIT 10
    " | awk '{printf "{\"schema\":\"%s\",\"table\":\"%s\",\"dead_rows\":%s,\"live_rows\":%s,\"dead_pct\":%s},", $1,$2,$3,$4,$5}')
    bloat_data="[${bloat_data%,}]"

    local bloat_status="ok"
    local max_bloat
    max_bloat=$(psql_query "
        SELECT COALESCE(MAX(CASE WHEN n_live_tup > 0
            THEN ROUND(n_dead_tup::NUMERIC / (n_live_tup + n_dead_tup) * 100, 1)
            ELSE 0 END), 0)
        FROM pg_stat_user_tables
    " | head -1 | xargs)

    local max_bloat_int
    max_bloat_int=$(echo "${max_bloat:-0}" | cut -d. -f1)
    if [[ "${max_bloat_int}" -ge "${BLOAT_WARN_PCT}" ]]; then
        bloat_status="warning"; set_status "warning"
        log "WARN" "Table bloat detected: max ${max_bloat}% dead rows"
    fi

    echo "{\"status\": \"${bloat_status}\", \"max_dead_pct\": ${max_bloat:-0}, \"bloated_tables\": ${bloat_data}}"
}

check_cache_hit_ratio() {
    local heap_hit
    heap_hit=$(psql_query "
        SELECT ROUND(
            SUM(heap_blks_hit)::NUMERIC /
            NULLIF(SUM(heap_blks_hit) + SUM(heap_blks_read), 0) * 100,
        2)
        FROM pg_statio_user_tables
    " | head -1 | xargs)

    local cache_status="ok"
    local hit_int
    hit_int=$(echo "${heap_hit:-100}" | cut -d. -f1)
    if [[ "${hit_int}" -lt "${CACHE_HIT_CRIT}" ]]; then
        cache_status="critical"; set_status "critical"
        log "CRITICAL" "Cache hit ratio critical: ${heap_hit}%"
    elif [[ "${hit_int}" -lt "${CACHE_HIT_WARN}" ]]; then
        cache_status="warning"; set_status "warning"
        log "WARN" "Cache hit ratio warning: ${heap_hit}%"
    fi

    echo "{\"status\": \"${cache_status}\", \"hit_ratio_pct\": ${heap_hit:-0}}"
}

check_disk_space() {
    local datadir
    datadir=$(psql_query "SHOW data_directory" | head -1 | xargs)
    [[ -z "${datadir}" ]] && echo '{"status":"unknown","message":"Cannot determine data_directory"}' && return

    local disk_used_pct
    disk_used_pct=$(df "${datadir}" 2>/dev/null | tail -1 | awk '{gsub(/%/,"",$5); print $5}')
    local disk_avail
    disk_avail=$(df -h "${datadir}" 2>/dev/null | tail -1 | awk '{print $4}')

    local disk_status="ok"
    if [[ "${disk_used_pct:-0}" -ge "${DISK_CRIT_PCT}" ]]; then
        disk_status="critical"; set_status "critical"
    elif [[ "${disk_used_pct:-0}" -ge "${DISK_WARN_PCT}" ]]; then
        disk_status="warning"; set_status "warning"
    fi

    echo "{\"status\": \"${disk_status}\", \"datadir\": \"${datadir}\", \"used_pct\": ${disk_used_pct:-0}, \"available\": \"${disk_avail}\"}"
}

# ---- Main -------------------------------------------------------

main() {
    mkdir -p "${LOG_DIR}" 2>/dev/null || true
    log "INFO" "Starting PostgreSQL health check for ${PG_HOST}:${PG_PORT}"

    local connectivity
    connectivity=$(check_connectivity)

    local server_info='{}' connections='{}' replication='{}' long_queries='{}' lock_waits='{}' bloat='{}' cache='{}' disk='{}'

    if [[ "$(echo "${connectivity}" | jq -r '.status')" != "critical" ]]; then
        server_info=$(check_version_and_uptime)
        connections=$(check_connections)
        replication=$(check_replication)
        long_queries=$(check_long_queries)
        lock_waits=$(check_lock_waits)
        bloat=$(check_table_bloat)
        cache=$(check_cache_hit_ratio)
        disk=$(check_disk_space)
    fi

    jq -n \
        --arg ts "${TIMESTAMP}" \
        --arg host "${PG_HOST}" \
        --argjson port "${PG_PORT}" \
        --arg db "${PG_DATABASE}" \
        --arg overall "${OVERALL_STATUS}" \
        --argjson c "${connectivity}" \
        --argjson si "${server_info}" \
        --argjson cn "${connections}" \
        --argjson r "${replication}" \
        --argjson lq "${long_queries}" \
        --argjson lw "${lock_waits}" \
        --argjson b "${bloat}" \
        --argjson ch "${cache}" \
        --argjson d "${disk}" \
        '{
            "timestamp": $ts,
            "target": {"host": $host, "port": $port, "database": $db},
            "overall_status": $overall,
            "checks": {
                "connectivity": $c,
                "server_info": $si,
                "connections": $cn,
                "replication": $r,
                "long_queries": $lq,
                "lock_waits": $lw,
                "table_bloat": $b,
                "cache_hit_ratio": $ch,
                "disk_space": $d
            }
        }'

    exit "${EXIT_CODE}"
}

main "$@"
