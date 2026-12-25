"""Tests for dbdops v1.2 backup and disaster recovery RPO/RTO auditor."""

from __future__ import annotations

from scripts.dr_auditor import DatabaseDrPosture, audit_dr_posture


def test_compliant_db_scores_100() -> None:
    report = audit_dr_posture([DatabaseDrPosture("orders-pg", True, 5, 0.5, 30, 12.0, 15, True)])
    assert report["compliant"] is True
    assert report["dr_readiness_score"] == 100.0
    assert len(report["attestation_sha256"]) == 64


def test_noncompliant_db_flags_rpo_rto_and_pitr() -> None:
    report = audit_dr_posture([DatabaseDrPosture("legacy-mysql", False, 5, 18.0, 30, 55.0, 180, False)])
    assert report["compliant"] is False
    codes = {f["code"] for f in report["findings"]}
    assert {"NO_PITR_WAL", "RPO_BREACH", "RTO_BREACH", "STALE_RESTORE_DRILL", "NO_CROSS_REGION_BACKUP"}.issubset(codes)
