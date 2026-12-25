from __future__ import annotations

from pathlib import Path

from scripts.iac_audit import audit_iac_paths, audit_iac_text

REPO_ROOT = Path(__file__).resolve().parent.parent


def test_repo_terraform_and_ansible_pass_error_checks():
    report = audit_iac_paths([REPO_ROOT / "terraform", REPO_ROOT / "ansible"])
    assert report["files_audited"] >= 10
    assert report["error_count"] == 0
    assert report["passed"] is True
    assert len(report["audit_sha256"]) == 64


def test_iac_auditor_detects_insecure_db_settings_and_hardcoded_secrets():
    bad_tf = """
    resource "aws_db_instance" "prod" {
      publicly_accessible     = true
      storage_encrypted       = false
      backup_retention_period = 0
      password                = "SuperSecretProd99!"
      cidr_blocks             = ["0.0.0.0/0"]
    }
    """
    findings = audit_iac_text(bad_tf, filename="bad.tf")
    rules = {f.rule_id for f in findings}
    assert {"IAC001", "IAC002", "IAC003", "IAC004", "IAC005"} == rules

    # Templated / Vault variables should not trigger IAC001
    safe_tf = 'password = "${var.db_master_password}"\nstorage_encrypted = true\n'
    assert audit_iac_text(safe_tf, filename="safe.tf") == []
