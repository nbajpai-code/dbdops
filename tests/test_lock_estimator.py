"""Unit tests for scripts.lock_estimator."""

import pytest

from scripts.lock_estimator import estimate_ddl_lock_blast


def test_estimate_ddl_lock_blast_critical_vs_concurrently() -> None:
    crit = estimate_ddl_lock_blast("ALTER TABLE orders ADD COLUMN status TEXT", table_tps=250.0, longest_active_tx_sec=8.0)
    assert crit.risk_tier == "CRITICAL"
    assert crit.estimated_blocked_queries >= 2000

    safe = estimate_ddl_lock_blast("CREATE INDEX CONCURRENTLY idx_orders_status ON orders(status)", table_tps=500.0, longest_active_tx_sec=10.0)
    assert safe.risk_tier == "LOW"
    assert safe.estimated_blocked_queries == 0


def test_estimate_ddl_lock_blast_validation() -> None:
    with pytest.raises(ValueError):
        estimate_ddl_lock_blast("", 100.0, 1.0)
    with pytest.raises(ValueError):
        estimate_ddl_lock_blast("ALTER TABLE t", -1.0, 1.0)
