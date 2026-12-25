"""Zero-downtime DDL lock-queue amplification and blast-radius estimator."""

from __future__ import annotations

import math
from dataclasses import asdict, dataclass
from typing import Dict


@dataclass(frozen=True)
class DdlLockRiskReport:
    """Estimated query queueing blast radius when running a blocking DDL statement."""

    operation: str
    table_tps: float
    longest_active_tx_sec: float
    ddl_exec_sec: float
    estimated_wait_sec: float
    estimated_blocked_queries: int
    risk_tier: str
    recommended_lock_timeout_ms: int
    recommendation: str

    def to_dict(self) -> Dict[str, object]:
        return asdict(self)


def estimate_ddl_lock_blast(
    operation: str,
    table_tps: float,
    longest_active_tx_sec: float,
    ddl_exec_sec: float = 0.2,
) -> DdlLockRiskReport:
    """Estimate blocked query queue behind an ACCESS EXCLUSIVE DDL lock request."""
    if not operation.strip():
        raise ValueError("operation cannot be empty.")
    if table_tps < 0 or longest_active_tx_sec < 0 or ddl_exec_sec < 0:
        raise ValueError("table_tps, longest_active_tx_sec, and ddl_exec_sec must be non-negative.")

    # Even a fast DDL waits behind the longest active tx, blocking all new queries arriving during wait + exec
    total_block_sec = longest_active_tx_sec + ddl_exec_sec
    blocked_queries = math.ceil(table_tps * total_block_sec)

    op_upper = operation.upper()
    is_concurrent = "CONCURRENTLY" in op_upper

    if is_concurrent:
        blocked_queries = 0
        risk = "LOW"
        rec = "Safe online operation (CONCURRENTLY avoids ACCESS EXCLUSIVE table lock)."
    elif blocked_queries >= 500 or total_block_sec >= 5.0:
        risk = "CRITICAL"
        rec = "Abort online run; set lock_timeout=2000ms with retry loop or use CONCURRENTLY / expand-contract."
    elif blocked_queries >= 50 or total_block_sec >= 1.5:
        risk = "ELEVATED"
        rec = "Set lock_timeout=2000ms and statement_timeout before running during low-traffic window."
    else:
        risk = "LOW"
        rec = "Acceptable lock window; still guard with lock_timeout=2000ms."

    return DdlLockRiskReport(
        operation=operation.strip(),
        table_tps=table_tps,
        longest_active_tx_sec=longest_active_tx_sec,
        ddl_exec_sec=ddl_exec_sec,
        estimated_wait_sec=round(total_block_sec, 3),
        estimated_blocked_queries=blocked_queries,
        risk_tier=risk,
        recommended_lock_timeout_ms=2000,
        recommendation=rec,
    )
