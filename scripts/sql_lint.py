#!/usr/bin/env python3
"""
Zero-Downtime SQL Migration Linter & Safety Gate for dbdops (v1.1.0).

Scans Flyway and Liquibase SQL migrations (MySQL, PostgreSQL, Vertica) for
destructive or lock-hazardous statements before CI deployment:
- SQL001 (ERROR): DROP TABLE / DROP DATABASE without IF EXISTS
- SQL002 (ERROR): DELETE FROM / UPDATE missing a WHERE clause
- SQL003 (ERROR): TRUNCATE TABLE in versioned migration
- SQL004 (WARN):  CREATE TABLE without IF NOT EXISTS
- SQL005 (WARN):  ALTER TABLE ... ADD COLUMN ... NOT NULL without DEFAULT
- SQL006 (WARN):  SELECT * usage in migration/view definitions

Zero extra dependencies (Python stdlib only).
"""

from __future__ import annotations

import argparse
from dataclasses import asdict, dataclass
import json
from pathlib import Path
import re
import sys
from typing import Any, Dict, List, Sequence

_LINE_COMMENT_RE = re.compile(r"--[^\n]*")
_BLOCK_COMMENT_RE = re.compile(r"/\*.*?\*/", flags=re.DOTALL)

_DROP_UNSAFE_RE = re.compile(r"\bDROP\s+(?:TABLE|DATABASE)\s+(?!IF\s+EXISTS\b)", re.IGNORECASE)
_TRUNCATE_RE = re.compile(r"\bTRUNCATE\s+TABLE\b", re.IGNORECASE)
_CREATE_TABLE_RE = re.compile(r"\bCREATE\s+(?:TEMPORARY\s+)?TABLE\s+(?!IF\s+NOT\s+EXISTS\b)", re.IGNORECASE)
_ALTER_NOT_NULL_RE = re.compile(
    r"\bALTER\s+TABLE\b[^;]*\bADD\s+(?:COLUMN\s+)?[^;]*\bNOT\s+NULL\b",
    re.IGNORECASE | re.DOTALL,
)
_SELECT_STAR_RE = re.compile(r"\bSELECT\s+\*\s+FROM\b", re.IGNORECASE)
_DELETE_RE = re.compile(r"\bDELETE\s+FROM\b[^;]*", re.IGNORECASE | re.DOTALL)
_UPDATE_RE = re.compile(r"\bUPDATE\s+\S+\s+SET\b[^;]*", re.IGNORECASE | re.DOTALL)


@dataclass(frozen=True)
class LintFinding:
    rule_id: str
    severity: str  # ERROR | WARN
    file: str
    message: str


def _strip_sql_comments(sql: str) -> str:
    no_block = _BLOCK_COMMENT_RE.sub(" ", sql)
    return _LINE_COMMENT_RE.sub(" ", no_block)


def lint_sql_text(sql: str, *, filename: str = "<memory>") -> List[LintFinding]:
    """Lint a single SQL migration script for destructive and non-idempotent patterns."""
    allow_destructive = "allow-destructive" in sql.lower()
    cleaned = _strip_sql_comments(sql)
    findings: List[LintFinding] = []

    if not allow_destructive:
        if _DROP_UNSAFE_RE.search(cleaned):
            findings.append(
                LintFinding(
                    "SQL001",
                    "ERROR",
                    filename,
                    "DROP TABLE/DATABASE without IF EXISTS (add '-- allow-destructive' if intentional).",
                )
            )
        if _TRUNCATE_RE.search(cleaned):
            findings.append(
                LintFinding(
                    "SQL003",
                    "ERROR",
                    filename,
                    "TRUNCATE TABLE found in migration (data-loss hazard).",
                )
            )
        for m in _DELETE_RE.finditer(cleaned):
            if not re.search(r"\bWHERE\b", m.group(0), re.IGNORECASE):
                findings.append(
                    LintFinding("SQL002", "ERROR", filename, "DELETE FROM without WHERE clause.")
                )
        for m in _UPDATE_RE.finditer(cleaned):
            if not re.search(r"\bWHERE\b", m.group(0), re.IGNORECASE):
                findings.append(
                    LintFinding("SQL002", "ERROR", filename, "UPDATE ... SET without WHERE clause.")
                )

    if _CREATE_TABLE_RE.search(cleaned):
        findings.append(
            LintFinding("SQL004", "WARN", filename, "CREATE TABLE without IF NOT EXISTS.")
        )

    for m in _ALTER_NOT_NULL_RE.finditer(cleaned):
        if not re.search(r"\bDEFAULT\b", m.group(0), re.IGNORECASE):
            findings.append(
                LintFinding(
                    "SQL005",
                    "WARN",
                    filename,
                    "ALTER TABLE ADD COLUMN NOT NULL without DEFAULT (zero-downtime lock/failure risk).",
                )
            )

    if _SELECT_STAR_RE.search(cleaned):
        findings.append(
            LintFinding("SQL006", "WARN", filename, "SELECT * found; prefer explicit column lists.")
        )

    return findings


def lint_paths(paths: Sequence[Path]) -> Dict[str, Any]:
    """Scan all SQL files across the given directories/files and aggregate lint results."""
    sql_files: List[Path] = []
    for p in paths:
        if p.is_file() and p.suffix.lower() == ".sql":
            sql_files.append(p)
        elif p.is_dir():
            sql_files.extend(sorted(p.rglob("*.sql")))

    all_findings: List[LintFinding] = []
    for f in sql_files:
        text = f.read_text(encoding="utf-8", errors="replace")
        all_findings.extend(lint_sql_text(text, filename=str(f)))

    errors = [x for x in all_findings if x.severity == "ERROR"]
    warnings = [x for x in all_findings if x.severity == "WARN"]
    return {
        "files_scanned": len(sql_files),
        "error_count": len(errors),
        "warning_count": len(warnings),
        "passed": len(errors) == 0,
        "findings": [asdict(x) for x in all_findings],
    }


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Zero-Downtime SQL Migration Linter (dbdops)")
    parser.add_argument("paths", nargs="*", default=["flyway", "liquibase"])
    parser.add_argument("--strict", action="store_true", help="Fail on warnings as well as errors")
    args = parser.parse_args(argv)

    targets = [Path(p) for p in args.paths if Path(p).exists()]
    report = lint_paths(targets)
    print(json.dumps(report, indent=2))
    if report["error_count"] > 0 or (args.strict and report["warning_count"] > 0):
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
