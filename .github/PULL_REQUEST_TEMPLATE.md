## Pull Request Checklist

### General
- [ ] PR title is descriptive (e.g., `feat(liquibase): add alarm_history index for SRMDB`)
- [ ] Changes are focused and minimal (one concern per PR)
- [ ] No secrets, passwords, or sensitive data committed

### For Schema Migrations (Liquibase / Flyway)
- [ ] Changeset ID follows convention: `YYYY-MM-DD-NNN-description`
- [ ] Author field populated
- [ ] Tested against local Docker environment (`docker compose up`)
- [ ] Rollback statement included (Liquibase) or manually tested rollback documented
- [ ] No destructive DDL without explicit approval (DROP TABLE, TRUNCATE)
- [ ] Indexes added for new foreign keys
- [ ] Migration runs cleanly on a fresh database
- [ ] Migration is idempotent where applicable

### For Terraform
- [ ] `terraform fmt` run
- [ ] `terraform validate` passes
- [ ] Variables have descriptions and types
- [ ] No hardcoded credentials
- [ ] Outputs documented

### For Ansible
- [ ] Playbook passes `ansible-lint`
- [ ] No hardcoded passwords (use ansible-vault)
- [ ] Handlers used for service restarts
- [ ] Idempotent (can run multiple times safely)

### For dbt
- [ ] Models have descriptions in schema.yml
- [ ] Tests added for new models (not_null, unique at minimum)
- [ ] `dbt compile` and `dbt parse` pass
- [ ] No raw table references in marts (use ref() / source())

### For Scripts
- [ ] Script is executable (`chmod +x`)
- [ ] Script has usage/help text (`--help`)
- [ ] Error handling with `set -euo pipefail`
- [ ] Tested on both macOS and Linux

### Documentation
- [ ] README updated if adding new files or directories
- [ ] Inline comments explain non-obvious logic
- [ ] DX NetOps context notes added where relevant

---

## Description of Changes

<!-- Describe your changes here -->

## Related Issues

Closes #

## Testing Done

<!-- How did you verify this works? -->
