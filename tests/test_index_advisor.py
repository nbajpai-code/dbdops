"""Tests for dbdops v1.2 SQL composite index advisor."""

from __future__ import annotations

from scripts.index_advisor import ExistingIndex, QueryPattern, advise_indexes


def test_esr_recommendation_and_redundant_prefix_detection() -> None:
    report = advise_indexes(
        queries=[
            QueryPattern("orders", equality_cols=("tenant_id", "status"), sort_cols=("created_at",), range_cols=("amount",)),
        ],
        existing_indexes=[
            ExistingIndex("idx_orders_tenant", "orders", ("tenant_id",)),
            ExistingIndex("idx_orders_tenant_status", "orders", ("tenant_id", "status")),
        ],
    )
    assert len(report["recommendations"]) == 1
    assert report["recommendations"][0]["columns"] == ["tenant_id", "status", "created_at", "amount"]
    assert "CREATE INDEX CONCURRENTLY" in report["recommendations"][0]["ddl"]
    assert len(report["redundant_indexes"]) == 1
    assert report["redundant_indexes"][0]["redundant_index"] == "idx_orders_tenant"
    assert len(report["attestation_sha256"]) == 64
