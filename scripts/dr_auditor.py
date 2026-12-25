#!/usr/bin/env python3
"""Zero-dependency Database Backup & Disaster Recovery RPO/RTO Auditor (dbdops v1.2)."""

from __future__ import annotations

import hashlib
import json
from dataclasses import asdict, dataclass
from typing import Any, Dict, List, Sequence


@dataclass(frozen=True)
class DatabaseDrPosture:
    db_name: str
    pitr_wal_archiving: bool
    rpo_target_minutes: int
    actual_replication_lag_minutes: float
    rto_target_minutes: int
    last_restore_drill_minutes: float
    days_since_last_restore_drill: int
    cross_region_backup: bool = True


def audit_dr_posture(databases: Sequence[DatabaseDrPosture]) -> Dict[str, Any]:
    """Audit databases against RPO, RTO, PITR WAL archiving, and restore-drill freshness."""
    findings: List[Dict[str, str]] = []
    penalty = 0.0

    for db in databases:
        if not db.pitr_wal_archiving:
            findings.append({"db": db.db_name, "severity": "critical", "code": "NO_PITR_WAL", "detail": "Point-in-time recovery (WAL archiving) disabled"})
            penalty += 30.0
        if db.actual_replication_lag_minutes > db.rpo_target_minutes:
            findings.append({"db": db.db_name, "severity": "critical", "code": "RPO_BREACH", "detail": f"Lag {db.actual_replication_lag_minutes}m > RPO {db.rpo_target_minutes}m"})
            penalty += 25.0
        if db.last_restore_drill_minutes > db.rto_target_minutes:
            findings.append({"db": db.db_name, "severity": "high", "code": "RTO_BREACH", "detail": f"Restore drill {db.last_restore_drill_minutes}m > RTO {db.rto_target_minutes}m"})
            penalty += 20.0
        if db.days_since_last_restore_drill > 90:
            findings.append({"db": db.db_name, "severity": "medium", "code": "STALE_RESTORE_DRILL", "detail": f"Last restore drill {db.days_since_last_restore_drill}d ago (>90d)"})
            penalty += 10.0
        if not db.cross_region_backup:
            findings.append({"db": db.db_name, "severity": "high", "code": "NO_CROSS_REGION_BACKUP", "detail": "No cross-region backup copy configured"})
            penalty += 15.0

    score = max(0.0, round(100.0 - penalty, 2))
    core = {
        "database_count": len(databases),
        "finding_count": len(findings),
        "dr_readiness_score": score,
        "compliant": score >= 85.0 and not any(f["severity"] == "critical" for f in findings),
        "findings": findings,
        "databases": [asdict(d) for d in databases],
    }
    canonical = json.dumps(core, sort_keys=True, separators=(",", ":")).encode("utf-8")
    return {**core, "attestation_sha256": hashlib.sha256(canonical).hexdigest()}


if __name__ == "__main__":
    sample = audit_dr_posture([DatabaseDrPosture("orders-pg", True, 5, 0.8, 30, 14.0, 22, True)])
    print(json.dumps(sample, indent=2))
