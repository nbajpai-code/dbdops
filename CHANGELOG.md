# Changelog

All notable changes to **dbdops** are documented in this file.
This project follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.3.0] - 2026-12-25

### Added
- **PostgreSQL/MySQL PgBouncer Connection-Pool Sizing Calculator (`scripts/pool_sizer.py`, #19, #22):** Sizes transaction-mode connection pools using hardware bounds + Little's Law queueing, backend RAM footprint, and starvation risk alerts.
- **Zero-Downtime DDL Lock-Queue Blast-Radius Estimator (`scripts/lock_estimator.py`, #20, #23):** Estimates `ACCESS EXCLUSIVE` lock amplification under concurrent TPS and recommends safe `lock_timeout` / `CONCURRENTLY` patterns.

## [1.2.0] - 2026-12-25

### Added
- **SQL Composite Index & Redundant-Index Advisor (`scripts/index_advisor.py`, #16):** Applies the Equality-Sort-Range (ESR) rule to recommend `CREATE INDEX CONCURRENTLY` DDL and detects redundant left-prefix indexes with SHA-256 attestations.
- **Database Backup & DR RPO/RTO Compliance Auditor (`scripts/dr_auditor.py`, #17):** Audits PITR WAL archiving, replication lag vs. RPO, restore drill duration vs. RTO, drill freshness, and cross-region backup posture.

## [1.1.0] - 2026-12-25

### Added
- **Zero-Downtime SQL Migration Linter (`scripts/sql_lint.py`, #13):** Scans Flyway & Liquibase SQL migrations across MySQL, PostgreSQL, and Vertica for destructive DDL (`DROP TABLE`/`TRUNCATE`), missing `WHERE` clauses, non-idempotent `CREATE TABLE`, and `ALTER TABLE ... NOT NULL` without `DEFAULT`.
- **Terraform & Ansible Database IaC Security Auditor (`scripts/iac_audit.py`, #14):** Audits `.tf` and Ansible `.yml`/`.yaml` configs for hardcoded credentials, `publicly_accessible = true`, disabled storage encryption, `0.0.0.0/0` CIDRs, and zero backup retention with a SHA-256 posture digest.
- **Automated Pytest, Ruff & Bandit CI Gates (`.github/workflows/validate-static.yml`, `scripts/verify_static.sh`):** Wired SQL linter, IaC auditor, Ruff, Bandit SAST, and pytest suite directly into static validation and release checks.

## [1.0.0] - 2026-12-24

### Added
- **Database DevOps IaC Reference Templates:** Terraform modules, Ansible playbooks, Flyway & Liquibase migration examples, dbt pipelines, Docker stacks, and monitoring configs.
- **Static CI Validation & Hygiene:** Automated offline YAML/JSON/shell/Terraform validation workflow, Dependabot config, and `scripts/verify_static.sh`.
- **Automated Releases:** Tag-triggered GitHub Release workflow.
