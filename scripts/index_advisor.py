#!/usr/bin/env python3
"""Zero-dependency SQL Composite Index & Redundant-Index Advisor (dbdops v1.2).

Applies the B-Tree Equality-Sort-Range (ESR) rule:
- Recommends optimal composite index column order (equality predicates first,
  then sort/GROUP BY columns, then range predicates last)
- Detects left-prefix redundant indexes (e.g., (a) covered by (a, b))
- Emits deterministic SHA-256 index review digest
"""

from __future__ import annotations

import hashlib
import json
from dataclasses import dataclass
from typing import Any, Dict, List, Sequence, Tuple


@dataclass(frozen=True)
class QueryPattern:
    table: str
    equality_cols: Tuple[str, ...] = ()
    sort_cols: Tuple[str, ...] = ()
    range_cols: Tuple[str, ...] = ()


@dataclass(frozen=True)
class ExistingIndex:
    name: str
    table: str
    columns: Tuple[str, ...]


def advise_indexes(
    queries: Sequence[QueryPattern],
    existing_indexes: Sequence[ExistingIndex] = (),
) -> Dict[str, Any]:
    """Recommend ESR-ordered composite indexes and flag redundant left-prefix indexes."""
    recommendations: List[Dict[str, Any]] = []
    existing_by_table: Dict[str, List[ExistingIndex]] = {}
    for idx in existing_indexes:
        existing_by_table.setdefault(idx.table, []).append(idx)

    for q in queries:
        ordered: List[str] = []
        for col in (*q.equality_cols, *q.sort_cols, *q.range_cols):
            if col not in ordered:
                ordered.append(col)
        if not ordered:
            continue
        ordered_tuple = tuple(ordered)
        covered = any(
            idx.columns[: len(ordered_tuple)] == ordered_tuple
            for idx in existing_by_table.get(q.table, [])
        )
        if not covered:
            idx_name = f"idx_{q.table}_{'_'.join(ordered)}"
            recommendations.append(
                {
                    "table": q.table,
                    "columns": ordered,
                    "ddl": f"CREATE INDEX CONCURRENTLY {idx_name} ON {q.table} ({', '.join(ordered)});",
                    "rule": "ESR_EQUALITY_SORT_RANGE",
                }
            )

    redundant: List[Dict[str, Any]] = []
    for table, idxs in existing_by_table.items():
        for i, a in enumerate(idxs):
            for j, b in enumerate(idxs):
                if i == j:
                    continue
                if len(a.columns) < len(b.columns) and b.columns[: len(a.columns)] == a.columns:
                    redundant.append(
                        {
                            "table": table,
                            "redundant_index": a.name,
                            "covered_by": b.name,
                            "columns": list(a.columns),
                        }
                    )
                    break

    core = {
        "queries_analyzed": len(queries),
        "existing_indexes": len(existing_indexes),
        "recommendations": recommendations,
        "redundant_indexes": redundant,
    }
    canonical = json.dumps(core, sort_keys=True, separators=(",", ":")).encode("utf-8")
    return {**core, "attestation_sha256": hashlib.sha256(canonical).hexdigest()}


if __name__ == "__main__":
    sample = advise_indexes(
        [QueryPattern("orders", equality_cols=("tenant_id", "status"), sort_cols=("created_at",), range_cols=("amount",))],
        [ExistingIndex("idx_orders_tenant", "orders", ("tenant_id",)), ExistingIndex("idx_orders_tenant_status", "orders", ("tenant_id", "status"))],
    )
    print(json.dumps(sample, indent=2))
