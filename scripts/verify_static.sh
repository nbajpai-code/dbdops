#!/usr/bin/env bash
set -euo pipefail

echo "[dbdops] Verifying shell scripts and repository structure..."
for f in $(find scripts -type f -name '*.sh' 2>/dev/null || true); do
  bash -n "$f"
done
test -d terraform
test -d ansible
test -d flyway
test -d liquibase

echo "[dbdops] Running zero-downtime SQL migration linter..."
python3 scripts/sql_lint.py flyway liquibase >/dev/null

echo "[dbdops] Running Terraform/Ansible database IaC security auditor..."
python3 scripts/iac_audit.py terraform ansible >/dev/null

echo "[dbdops] All static verification gates passed."
