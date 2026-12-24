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
echo "[dbdops] Static structure and shell syntax verified."
