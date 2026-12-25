from __future__ import annotations

from pathlib import Path

from scripts.sql_lint import lint_paths, lint_sql_text

REPO_ROOT = Path(__file__).resolve().parent.parent


def test_repo_flyway_and_liquibase_migrations_have_zero_errors():
    report = lint_paths([REPO_ROOT / "flyway", REPO_ROOT / "liquibase"])
    assert report["files_scanned"] >= 10
    assert report["error_count"] == 0
    assert report["passed"] is True


def test_sql_linter_catches_destructive_and_lock_hazardous_ddl():
    bad_sql = """
    DROP TABLE users;
    DELETE FROM sessions;
    TRUNCATE TABLE audit_log;
    ALTER TABLE device ADD COLUMN region VARCHAR(32) NOT NULL;
    """
    findings = lint_sql_text(bad_sql, filename="V99__bad.sql")
    rules = {f.rule_id for f in findings}
    assert {"SQL001", "SQL002", "SQL003", "SQL005"}.issubset(rules)

    # Explicit opt-in comment suppresses destructive errors
    override = "-- allow-destructive\nDROP TABLE legacy_tmp;"
    assert [f for f in lint_sql_text(override) if f.severity == "ERROR"] == []
