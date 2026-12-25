"""PostgreSQL & MySQL PgBouncer connection-pool sizing and queueing calculator."""

from __future__ import annotations

import math
from dataclasses import asdict, dataclass
from typing import Dict


@dataclass(frozen=True)
class PoolSizingPlan:
    """Recommended database connection-pool topology and memory footprint."""

    engine: str
    cpu_cores: int
    recommended_pool_size: int
    max_client_conn: int
    estimated_backend_ram_mb: float
    target_tps: float
    pool_utilization: float
    starvation_risk: str

    def to_dict(self) -> Dict[str, object]:
        return asdict(self)


def size_connection_pool(
    cpu_cores: int,
    target_tps: float,
    avg_tx_ms: float,
    max_client_conn: int = 1000,
    engine: str = "postgresql",
    storage_type: str = "nvme",
) -> PoolSizingPlan:
    """Size a PgBouncer/ProxySQL transaction pool using core bounds and Little's Law."""
    if cpu_cores <= 0 or target_tps <= 0 or avg_tx_ms <= 0 or max_client_conn <= 0:
        raise ValueError("cpu_cores, target_tps, avg_tx_ms, and max_client_conn must be positive.")

    eng = engine.strip().lower()
    if eng not in {"postgresql", "mysql"}:
        raise ValueError("engine must be 'postgresql' or 'mysql'.")

    # Empirical hardware concurrency baseline + Little's Law active concurrency L = lambda * W
    spindle_factor = 4 if storage_type.lower() == "nvme" else 2
    hw_sweet_spot = cpu_cores * 2 + spindle_factor
    littles_concurrency = target_tps * (avg_tx_ms / 1000.0)
    needed_for_headroom = math.ceil(littles_concurrency / 0.75)

    # Cap at 4x cores to prevent context-switching & lock thrashing
    max_safe_pool = cpu_cores * 4
    recommended = max(hw_sweet_spot, min(needed_for_headroom, max_safe_pool))
    utilization = round(littles_concurrency / recommended, 3)

    if utilization >= 0.90:
        risk = "CRITICAL"
    elif utilization >= 0.75:
        risk = "ELEVATED"
    else:
        risk = "LOW"

    # Approximate per-backend RAM: ~10 MB for Postgres backend, ~4 MB for MySQL thread
    ram_per_conn = 10.0 if eng == "postgresql" else 4.0
    ram_mb = round(recommended * ram_per_conn, 1)

    return PoolSizingPlan(
        engine=eng,
        cpu_cores=cpu_cores,
        recommended_pool_size=recommended,
        max_client_conn=max_client_conn,
        estimated_backend_ram_mb=ram_mb,
        target_tps=target_tps,
        pool_utilization=utilization,
        starvation_risk=risk,
    )
