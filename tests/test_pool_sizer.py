"""Unit tests for scripts.pool_sizer."""

import pytest

from scripts.pool_sizer import size_connection_pool


def test_size_connection_pool_healthy_and_starved() -> None:
    ok = size_connection_pool(cpu_cores=8, target_tps=2000, avg_tx_ms=5.0, engine="postgresql")
    assert ok.recommended_pool_size == 20
    assert ok.starvation_risk == "LOW"
    assert ok.estimated_backend_ram_mb == 200.0

    heavy = size_connection_pool(cpu_cores=4, target_tps=2000, avg_tx_ms=10.0, engine="mysql")
    assert heavy.recommended_pool_size == 16
    assert heavy.starvation_risk == "CRITICAL"


def test_size_connection_pool_validation() -> None:
    with pytest.raises(ValueError):
        size_connection_pool(0, 100, 5.0)
    with pytest.raises(ValueError):
        size_connection_pool(4, 100, 5.0, engine="oracle")
