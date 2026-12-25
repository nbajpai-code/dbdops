#!/usr/bin/env python3
"""
Terraform & Ansible Database IaC Security Auditor for dbdops (v1.1.0).

Statically audits .tf and Ansible .yml/.yaml files for database security
misconfigurations with zero external dependencies:
- IAC001 (ERROR): Hardcoded plaintext password/secret (non-templated)
- IAC002 (ERROR): publicly_accessible = true on RDS / managed DB
- IAC003 (ERROR): storage_encrypted = false
- IAC004 (WARN):  Unrestricted 0.0.0.0/0 CIDR ingress
- IAC005 (WARN):  backup_retention_period = 0 (backups disabled)
"""

from __future__ import annotations

import argparse
from dataclasses import asdict, dataclass
import hashlib
import json
from pathlib import Path
import re
import sys
from typing import Any, Dict, List, Sequence

_PUBLIC_DB_RE = re.compile(r"^\s*publicly_accessible\s*=\s*true\b", re.IGNORECASE | re.MULTILINE)
_UNENCRYPTED_RE = re.compile(r"^\s*storage_encrypted\s*=\s*false\b", re.IGNORECASE | re.MULTILINE)
_ZERO_BACKUP_RE = re.compile(r"^\s*backup_retention_period\s*=\s*0\b", re.IGNORECASE | re.MULTILINE)
_OPEN_CIDR_RE = re.compile(r"['\"]0\.0\.0\.0/0['\"]")
_HARDCODED_SECRET_RE = re.compile(
    r"^\s*(?:password|master_password|db_password|secret_key)\s*[:=]\s*['\"]([^'\"\n]{6,})['\"]",
    re.IGNORECASE | re.MULTILINE,
)
_SAFE_PLACEHOLDER_MARKERS = ("${", "{{", "var.", "changeme", "example", "placeholder", "<", "vault_", "ssm:")


@dataclass(frozen=True)
class IacFinding:
    rule_id: str
    severity: str  # ERROR | WARN
    file: str
    message: str


def audit_iac_text(text: str, *, filename: str = "<memory>") -> List[IacFinding]:
    """Audit a single Terraform or Ansible file for database security issues."""
    # Drop comment-only lines before scanning
    active_lines = [
        line for line in text.splitlines() if not line.lstrip().startswith(("#", "//"))
    ]
    cleaned = "\n".join(active_lines)
    findings: List[IacFinding] = []

    if _PUBLIC_DB_RE.search(cleaned):
        findings.append(
            IacFinding("IAC002", "ERROR", filename, "Database configured with publicly_accessible = true.")
        )
    if _UNENCRYPTED_RE.search(cleaned):
        findings.append(
            IacFinding("IAC003", "ERROR", filename, "Database storage encryption explicitly disabled (storage_encrypted = false).")
        )
    if _ZERO_BACKUP_RE.search(cleaned):
        findings.append(
            IacFinding("IAC005", "WARN", filename, "Automated backups disabled (backup_retention_period = 0).")
        )
    if _OPEN_CIDR_RE.search(cleaned):
        findings.append(
            IacFinding("IAC004", "WARN", filename, "Unrestricted 0.0.0.0/0 CIDR block found; scope to VPC/bastion CIDR.")
        )

    for m in _HARDCODED_SECRET_RE.finditer(cleaned):
        val = m.group(1).strip().lower()
        if not any(marker in val for marker in _SAFE_PLACEHOLDER_MARKERS):
            findings.append(
                IacFinding("IAC001", "ERROR", filename, "Potential hardcoded plaintext database credential detected.")
            )

    return findings


def audit_iac_paths(paths: Sequence[Path]) -> Dict[str, Any]:
    """Audit all Terraform (.tf) and Ansible (.yml/.yaml) files under the given paths."""
    exts = {".tf", ".yml", ".yaml"}
    files: List[Path] = []
    for p in paths:
        if p.is_file() and p.suffix.lower() in exts:
            files.append(p)
        elif p.is_dir():
            files.extend(sorted(f for f in p.rglob("*") if f.is_file() and f.suffix.lower() in exts))

    all_findings: List[IacFinding] = []
    for f in files:
        all_findings.extend(audit_iac_text(f.read_text(encoding="utf-8", errors="replace"), filename=str(f)))

    errors = [x for x in all_findings if x.severity == "ERROR"]
    warnings = [x for x in all_findings if x.severity == "WARN"]
    report: Dict[str, Any] = {
        "files_audited": len(files),
        "error_count": len(errors),
        "warning_count": len(warnings),
        "passed": len(errors) == 0,
        "findings": [asdict(x) for x in all_findings],
    }
    canonical = json.dumps(report, sort_keys=True, separators=(",", ":")).encode("utf-8")
    report["audit_sha256"] = hashlib.sha256(canonical).hexdigest()
    return report


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Database IaC Security Auditor (dbdops)")
    parser.add_argument("paths", nargs="*", default=["terraform", "ansible"])
    parser.add_argument("--strict", action="store_true", help="Fail on warnings as well as errors")
    args = parser.parse_args(argv)

    targets = [Path(p) for p in args.paths if Path(p).exists()]
    report = audit_iac_paths(targets)
    print(json.dumps(report, indent=2))
    if report["error_count"] > 0 or (args.strict and report["warning_count"] > 0):
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
