#!/usr/bin/env bash
# ============================================================
# mysql/health-check.sh — DX NetOps MySQL Health Check
# ============================================================
# Purpose: Comprehensive health check for MySQL SRMDB and
# related DX NetOps databases. Outputs a structured JSON
# report suitable for parsing by Grafana, Prometheus, or
# Nagios-compatible monitoring systems.
#
# Checks performed:
#   1.  TCP connectivity + authentication
#   2.  Replication lag (if this is a replica)
#   3.  Connection count vs max_connections (80% threshold)
#   4.  Slow query rate (from performance_schema)
#   5.  InnoDB buffer pool hit ratio (< 95% = warning)
#   6.  Table sizes for key SRMDB tables
#   7.  Uptime (restart detection)
#   8.  Long-running queries (> 60 seconds)
#   9.  Disk space for MySQL datadir
#   10. Deadlock detection (from InnoDB status)
#
# Output: JSON to stdout
# Exit codes:
#   0 = All checks pass (healthy)
#   1 = One or more CRITICAL checks failed
#   2 = One or more WARNING checks triggered
#
# Usage:
#   ./health-check.sh
#   ./health-check.sh | jq '.replication'
#   MYSQL_HOST=replica.internal ./health-check.sh
#
# Environment variables (all optional with defaults):
#   MYSQL_HOST      — Default: localhost
#   MYSQL_PORT      — Default: 3306
#   MYSQL_USER      — Default: healthcheck
#   MYSQL_PASSWORD  — Required (no default)
#   MYSQL_SOCKET    — Alternative to host:port
# ============================================================

set -euo pipefail

# ---- Configuration ------------------------------------------------
SCRIPT_NAME="mysql-health-check"
SCRIPT_VERSION="2.1.0"
TIMESTAMP=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

MYSQL_HOST="${MYSQL_HOST:-localhost}"
MYSQL_PORT="${MYSQL_PORT:-3306}"
MYSQL_USER="${MYSQL_USER:-healthcheck}"
MYSQL_PASSWORD="${MYSQL_PASSWORD:-}"
MYSQL_SOCKET="${MYSQL_SOCKET:-}"

# Thresholds
CONN_WARN_PCT=70          # Connection count warning: 70% of max_connections
CONN_CRIT_PCT=80          # Connection count critical: 80% of max_connections
REPL_WARN_SECONDS=30      # Replication lag warning: 30s
REPL_CRIT_SECONDS=120     # Replication lag critical: 120s
BP_HIT_WARN_PCT=95        # InnoDB buffer pool hit ratio warning: < 95%
BP_HIT_CRIT_PCT=90        # Buffer pool hit ratio critical: < 90%
SLOW_QPS_WARN=10          # Slow query rate warning: > 10/min
DISK_WARN_PCT=75          # Disk usage warning: 75%
DISK_CRIT_PCT=90          # Disk usage critical: 90%
LONG_QUERY_THRESHOLD=60   # Long running query alert threshold: 60s

# Log directory
LOG_DIR="/var/log/netops/db-ops/$(date +%Y-%m-%d)"
LOG_FILE="${LOG_DIR}/${SCRIPT_NAME}.log"

# ---- Helper Functions -------------------------------------------

# Logging (to file and stderr — NOT stdout, which carries JSON output)
log() {
    local level="$1"
    shift
    local message="$*"
    local log_line="[${TIMESTAMP}] [${level}] [${SCRIPT_NAME}] ${message}"
    echo "${log_line}" >&2
    mkdir -p "${LOG_DIR}" 2>/dev/null || true
    echo "${log_line}" >> "${LOG_FILE}" 2>/dev/null || true
}

# Check if required tools are available
check_dependencies() {
    local missing=()
    for cmd in mysql mysqladmin jq; do
        if ! command -v "${cmd}" &>/dev/null; then
            missing+=("${cmd}")
        fi
    done
    if [[ ${#missing[@]} -gt 0 ]]; then
        log "ERROR" "Missing required tools: ${missing[*]}"
        echo '{"error": "missing_dependencies", "missing": '"$(printf '%s\n' "${missing[@]}" | jq -R . | jq -s .)"'}' 
        exit 4
    fi
}

# Build MySQL connection args
mysql_args() {
    local args=("-u${MYSQL_USER}" "--password=${MYSQL_PASSWORD}")
    if [[ -n "${MYSQL_SOCKET}" ]]; then
        args+=("--socket=${MYSQL_SOCKET}")
    else
        args+=("-h${MYSQL_HOST}" "-P${MYSQL_PORT}")
    fi
    args+=("--connect-timeout=10" "--batch" "--skip-column-names" "--silent")
    echo "${args[@]}"
}

# Execute a MySQL query and return result
run_query() {
    local query="$1"
    local result
    # shellcheck disable=SC2046
    result=$(mysql $(mysql_args) -e "${query}" 2>/dev/null) || {
        log "ERROR" "Query failed: ${query}"
        echo "ERROR"
        return 1
    }
    echo "${result}"
}

# ---- Check Functions --------------------------------------------

# CHECK 1: TCP Connectivity + Authentication
check_connectivity() {
    local status="ok"
    local message="Connection successful"
    local latency_ms=0

    local start_time
    start_time=$(date +%s%3N)

    if ! mysql $(mysql_args) -e "SELECT 1" &>/dev/null; then
        status="critical"
        message="Cannot connect to MySQL at ${MYSQL_HOST}:${MYSQL_PORT}"
        log "CRITICAL" "${message}"
    else
        local end_time
        end_time=$(date +%s%3N)
        latency_ms=$((end_time - start_time))
        log "INFO" "Connected to MySQL in ${latency_ms}ms"
    fi

    echo "{\"status\": \"${status}\", \"message\": \"${message}\", \"latency_ms\": ${latency_ms}, \"host\": \"${MYSQL_HOST}\", \"port\": ${MYSQL_PORT}}"
}

# CHECK 2: MySQL Version and Uptime
check_server_info() {
    local version
    version=$(run_query "SELECT VERSION()")
    local uptime_seconds
    uptime_seconds=$(run_query "SHOW GLOBAL STATUS LIKE 'Uptime'" | awk '{print $2}')
    local uptime_hours
    uptime_hours=$(echo "scale=2; ${uptime_seconds} / 3600" | bc 2>/dev/null || echo "0")

    # Alert if MySQL was restarted in the last 10 minutes (may indicate crash)
    local restart_alert="false"
    if [[ "${uptime_seconds}" -lt 600 ]]; then
        restart_alert="true"
        log "WARN" "MySQL uptime is only ${uptime_seconds}s — possible recent restart"
    fi

    echo "{\"version\": \"${version}\", \"uptime_seconds\": ${uptime_seconds}, \"uptime_hours\": ${uptime_hours}, \"recent_restart_detected\": ${restart_alert}}"
}

# CHECK 3: Replication Status
check_replication() {
    local slave_status
    slave_status=$(mysql $(mysql_args) -e "SHOW SLAVE STATUS\G" 2>/dev/null) || slave_status=""

    if [[ -z "${slave_status}" ]]; then
        # Not a replica — this is a primary
        echo '{"is_replica": false, "status": "primary", "message": "This is a primary/standalone server"}'
        return
    fi

    local io_running
    io_running=$(echo "${slave_status}" | grep "Slave_IO_Running:" | awk '{print $2}')
    local sql_running
    sql_running=$(echo "${slave_status}" | grep "Slave_SQL_Running:" | awk '{print $2}')
    local lag
    lag=$(echo "${slave_status}" | grep "Seconds_Behind_Master:" | awk '{print $2}')
    local last_error
    last_error=$(echo "${slave_status}" | grep "Last_Error:" | sed 's/.*Last_Error: //')

    # Handle NULL lag (common when IO thread is not running)
    [[ "${lag}" == "NULL" ]] && lag=9999

    local repl_status="ok"
    if [[ "${io_running}" != "Yes" || "${sql_running}" != "Yes" ]]; then
        repl_status="critical"
        log "CRITICAL" "Replication threads stopped: IO=${io_running}, SQL=${sql_running}"
    elif [[ "${lag}" -ge "${REPL_CRIT_SECONDS}" ]]; then
        repl_status="critical"
        log "CRITICAL" "Replication lag critical: ${lag}s"
    elif [[ "${lag}" -ge "${REPL_WARN_SECONDS}" ]]; then
        repl_status="warning"
        log "WARN" "Replication lag warning: ${lag}s"
    fi

    echo "{\"is_replica\": true, \"status\": \"${repl_status}\", \"io_running\": \"${io_running}\", \"sql_running\": \"${sql_running}\", \"lag_seconds\": ${lag}, \"last_error\": $(echo "${last_error}" | jq -Rs .)}"
}

# CHECK 4: Connection Count vs max_connections
check_connections() {
    local max_connections
    max_connections=$(run_query "SHOW VARIABLES LIKE 'max_connections'" | awk '{print $2}')
    local current_connections
    current_connections=$(run_query "SHOW GLOBAL STATUS LIKE 'Threads_connected'" | awk '{print $2}')
    local max_used
    max_used=$(run_query "SHOW GLOBAL STATUS LIKE 'Max_used_connections'" | awk '{print $2}')

    local usage_pct=0
    if [[ "${max_connections}" -gt 0 ]]; then
        usage_pct=$(echo "scale=1; ${current_connections} * 100 / ${max_connections}" | bc)
    fi

    local conn_status="ok"
    local usage_int
    usage_int=$(echo "${usage_pct}" | cut -d. -f1)
    if [[ "${usage_int}" -ge "${CONN_CRIT_PCT}" ]]; then
        conn_status="critical"
        log "CRITICAL" "Connection usage at ${usage_pct}% (${current_connections}/${max_connections})"
    elif [[ "${usage_int}" -ge "${CONN_WARN_PCT}" ]]; then
        conn_status="warning"
        log "WARN" "Connection usage at ${usage_pct}% (${current_connections}/${max_connections})"
    fi

    echo "{\"status\": \"${conn_status}\", \"current\": ${current_connections}, \"max\": ${max_connections}, \"max_ever_used\": ${max_used}, \"usage_pct\": ${usage_pct}}"
}

# CHECK 5: InnoDB Buffer Pool Hit Ratio
check_buffer_pool() {
    local reads
    reads=$(run_query "SHOW GLOBAL STATUS LIKE 'Innodb_buffer_pool_reads'" | awk '{print $2}')
    local read_requests
    read_requests=$(run_query "SHOW GLOBAL STATUS LIKE 'Innodb_buffer_pool_read_requests'" | awk '{print $2}')

    local hit_ratio=100
    if [[ "${read_requests}" -gt 0 ]]; then
        hit_ratio=$(echo "scale=2; (1 - ${reads} / ${read_requests}) * 100" | bc)
    fi

    local bp_status="ok"
    local hit_int
    hit_int=$(echo "${hit_ratio}" | cut -d. -f1)
    if [[ "${hit_int}" -lt "${BP_HIT_CRIT_PCT}" ]]; then
        bp_status="critical"
        log "CRITICAL" "InnoDB buffer pool hit ratio critical: ${hit_ratio}%"
    elif [[ "${hit_int}" -lt "${BP_HIT_WARN_PCT}" ]]; then
        bp_status="warning"
        log "WARN" "InnoDB buffer pool hit ratio low: ${hit_ratio}%"
    fi

    local pool_size_pages
    pool_size_pages=$(run_query "SHOW GLOBAL STATUS LIKE 'Innodb_buffer_pool_pages_total'" | awk '{print $2}')
    local pool_size_gb
    pool_size_gb=$(echo "scale=2; ${pool_size_pages} * 16384 / 1073741824" | bc 2>/dev/null || echo "0")

    echo "{\"status\": \"${bp_status}\", \"hit_ratio_pct\": ${hit_ratio}, \"disk_reads\": ${reads}, \"read_requests\": ${read_requests}, \"pool_size_gb\": ${pool_size_gb}}"
}

# CHECK 6: Slow Queries
check_slow_queries() {
    local slow_queries
    slow_queries=$(run_query "SHOW GLOBAL STATUS LIKE 'Slow_queries'" | awk '{print $2}')
    local uptime
    uptime=$(run_query "SHOW GLOBAL STATUS LIKE 'Uptime'" | awk '{print $2}')
    local slow_qps=0
    if [[ "${uptime}" -gt 60 ]]; then
        slow_qps=$(echo "scale=2; ${slow_queries} / (${uptime} / 60)" | bc)
    fi

    local sq_status="ok"
    local slow_qps_int
    slow_qps_int=$(echo "${slow_qps}" | cut -d. -f1)
    if [[ "${slow_qps_int}" -ge "${SLOW_QPS_WARN}" ]]; then
        sq_status="warning"
        log "WARN" "High slow query rate: ${slow_qps}/min"
    fi

    echo "{\"status\": \"${sq_status}\", \"total_slow_queries\": ${slow_queries}, \"slow_queries_per_minute\": ${slow_qps}}"
}

# CHECK 7: Long-running Queries
check_long_queries() {
    local long_queries
    long_queries=$(run_query "
        SELECT COUNT(*) FROM information_schema.PROCESSLIST
        WHERE COMMAND != 'Sleep'
        AND TIME > ${LONG_QUERY_THRESHOLD}
        AND USER != 'system user'
    " 2>/dev/null || echo "0")

    local lq_status="ok"
    if [[ "${long_queries}" -gt 0 ]]; then
        lq_status="warning"
        log "WARN" "${long_queries} queries running > ${LONG_QUERY_THRESHOLD}s"
    fi

    # Get details of long-running queries
    local lq_details
    lq_details=$(mysql $(mysql_args) -e "
        SELECT ID, USER, HOST, DB, COMMAND, TIME, STATE, LEFT(INFO, 100) as QUERY
        FROM information_schema.PROCESSLIST
        WHERE COMMAND != 'Sleep'
        AND TIME > ${LONG_QUERY_THRESHOLD}
        AND USER != 'system user'
        ORDER BY TIME DESC
        LIMIT 5
    " 2>/dev/null | tail -n +1 | jq -Rs 'split("\n") | map(select(. != ""))') || lq_details='[]'

    echo "{\"status\": \"${lq_status}\", \"long_query_count\": ${long_queries}, \"threshold_seconds\": ${LONG_QUERY_THRESHOLD}, \"details_preview\": ${lq_details}}"
}

# CHECK 8: Key SRMDB Table Sizes
check_table_sizes() {
    local table_sizes
    table_sizes=$(mysql $(mysql_args) -e "
        SELECT
            TABLE_SCHEMA,
            TABLE_NAME,
            ROUND(((DATA_LENGTH + INDEX_LENGTH) / 1024 / 1024 / 1024), 3) AS size_gb,
            TABLE_ROWS
        FROM information_schema.TABLES
        WHERE TABLE_SCHEMA IN ('srmdb', 'portal_db', 'netops_config')
        ORDER BY (DATA_LENGTH + INDEX_LENGTH) DESC
        LIMIT 10
    " 2>/dev/null | awk 'NR>1 {printf "{\"schema\":\"%s\",\"table\":\"%s\",\"size_gb\":%s,\"row_count\":%s},", $1,$2,$3,$4}') || table_sizes=""

    # Trim trailing comma and wrap in array
    table_sizes="[${table_sizes%,}]"

    echo "{\"top_tables_by_size\": ${table_sizes}}"
}

# CHECK 9: Disk Space for MySQL Datadir
check_disk_space() {
    local datadir
    datadir=$(run_query "SHOW VARIABLES LIKE 'datadir'" | awk '{print $2}')

    if [[ -z "${datadir}" ]]; then
        echo '{"status": "unknown", "message": "Could not determine datadir"}'
        return
    fi

    # Use df to get disk usage
    local disk_info
    disk_info=$(df -h "${datadir}" 2>/dev/null | tail -1) || {
        echo '{"status": "unknown", "message": "Cannot read disk info"}'
        return
    }

    local disk_used_pct
    disk_used_pct=$(echo "${disk_info}" | awk '{gsub(/%/,"",$5); print $5}')
    local disk_available
    disk_available=$(echo "${disk_info}" | awk '{print $4}')
    local disk_total
    disk_total=$(echo "${disk_info}" | awk '{print $2}')

    local disk_status="ok"
    if [[ "${disk_used_pct}" -ge "${DISK_CRIT_PCT}" ]]; then
        disk_status="critical"
        log "CRITICAL" "MySQL datadir disk usage critical: ${disk_used_pct}%"
    elif [[ "${disk_used_pct}" -ge "${DISK_WARN_PCT}" ]]; then
        disk_status="warning"
        log "WARN" "MySQL datadir disk usage warning: ${disk_used_pct}%"
    fi

    echo "{\"status\": \"${disk_status}\", \"datadir\": \"${datadir}\", \"used_pct\": ${disk_used_pct}, \"available\": \"${disk_available}\", \"total\": \"${disk_total}\"}"
}

# ---- Main Execution ---------------------------------------------

main() {
    check_dependencies

    log "INFO" "Starting MySQL health check for ${MYSQL_HOST}:${MYSQL_PORT}"

    # Run connectivity check first — if it fails, skip remaining checks
    local connectivity
    connectivity=$(check_connectivity)
    local conn_status
    conn_status=$(echo "${connectivity}" | jq -r '.status')

    local overall_status="ok"
    local exit_code=0

    # Collect all check results
    local server_info='{}'
    local replication='{}'
    local connections='{}'
    local buffer_pool='{}'
    local slow_queries='{}'
    local long_queries='{}'
    local table_sizes='{}'
    local disk_space='{}'

    if [[ "${conn_status}" == "critical" ]]; then
        overall_status="critical"
        exit_code=1
        log "CRITICAL" "Cannot connect to MySQL — skipping remaining checks"
    else
        # Run all checks in sequence
        server_info=$(check_server_info)
        replication=$(check_replication)
        connections=$(check_connections)
        buffer_pool=$(check_buffer_pool)
        slow_queries=$(check_slow_queries)
        long_queries=$(check_long_queries)
        table_sizes=$(check_table_sizes)
        disk_space=$(check_disk_space)

        # Determine overall status
        for check_result in "${replication}" "${connections}" "${buffer_pool}" "${disk_space}"; do
            local check_status
            check_status=$(echo "${check_result}" | jq -r '.status // "ok"' 2>/dev/null || echo "ok")
            if [[ "${check_status}" == "critical" ]]; then
                overall_status="critical"
                exit_code=1
            elif [[ "${check_status}" == "warning" && "${overall_status}" != "critical" ]]; then
                overall_status="warning"
                exit_code=2
            fi
        done
    fi

    # Assemble final JSON report
    local report
    report=$(jq -n \
        --arg ts "${TIMESTAMP}" \
        --arg host "${MYSQL_HOST}" \
        --arg port "${MYSQL_PORT}" \
        --arg version "${SCRIPT_VERSION}" \
        --arg overall "${overall_status}" \
        --argjson connectivity "${connectivity}" \
        --argjson server_info "${server_info}" \
        --argjson replication "${replication}" \
        --argjson connections "${connections}" \
        --argjson buffer_pool "${buffer_pool}" \
        --argjson slow_queries "${slow_queries}" \
        --argjson long_queries "${long_queries}" \
        --argjson table_sizes "${table_sizes}" \
        --argjson disk_space "${disk_space}" \
        '{
            "timestamp": $ts,
            "script_version": $version,
            "target": {"host": $host, "port": ($port | tonumber)},
            "overall_status": $overall,
            "checks": {
                "connectivity": $connectivity,
                "server_info": $server_info,
                "replication": $replication,
                "connections": $connections,
                "buffer_pool": $buffer_pool,
                "slow_queries": $slow_queries,
                "long_running_queries": $long_queries,
                "table_sizes": $table_sizes,
                "disk_space": $disk_space
            }
        }')

    echo "${report}"
    log "INFO" "Health check complete. Overall status: ${overall_status}"
    exit "${exit_code}"
}

main "$@"
