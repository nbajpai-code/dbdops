# CONTRIBUTING.md

# Contributing to dbdops

Thank you for contributing to the DX NetOps Database DevOps resource repository!

## Getting Started

1. Fork this repository
2. Clone your fork: `git clone https://github.com/YOUR-USERNAME/dbdops.git`
3. Add upstream remote: `git remote add upstream https://github.com/nbajpai-code/dbdops.git`
4. Create a branch: `git checkout -b feat/my-contribution`

## Local Development Setup

```bash
# Start all databases locally
cd docker/full-stack
cp .env.example .env
docker compose up -d

# Validate everything works
cd ../../liquibase
liquibase --defaults-file=liquibase-mysql.properties validate

cd ../flyway/mysql
flyway -configFiles=../../flyway/flyway.conf.template validate
```

## Types of Contributions

### 📝 New Liquibase Changeset
1. Create file in `liquibase/changelog/{db}/NNN-description.sql`
2. Follow naming: `YYYY-MM-DD-NNN-description`
3. Include rollback statement
4. Test locally with Docker MySQL/PostgreSQL

### 🚀 New Flyway Migration
1. Create file in `flyway/{db}/V{N}__{Description}.sql`
2. Never modify existing versioned migrations
3. Use repeatable (`R__`) for views/procedures

### 🏗️ Terraform Module Enhancement
1. Update `variables.tf` for new inputs (include `description` and `type`)
2. Update `outputs.tf` for new outputs
3. Run `terraform validate` and `terraform fmt`

### 📋 Ansible Playbook
1. Ensure idempotency (safe to run multiple times)
2. Use `ansible-vault` for any secrets
3. Run `ansible-lint playbooks/your-playbook.yml`

### 🐛 Bug Fix
1. Describe the bug in the PR
2. Include test that reproduces the bug
3. Fix and verify the test passes

## Pull Request Process

1. Update relevant README if adding new files/directories
2. Ensure CI passes (all GitHub Actions green)
3. Request review from at least one maintainer

## Code Style

- **SQL**: Uppercase keywords, lowercase identifiers, 4-space indent
- **YAML**: 2-space indent, quoted strings where ambiguous
- **Terraform**: Run `terraform fmt` before committing
- **Bash**: `set -euo pipefail` at top, functions for reusable logic

## Commit Message Format

```
type(scope): short description

Longer description if needed.

Refs: #issue-number
```

Types: `feat`, `fix`, `docs`, `refactor`, `test`, `chore`
Scopes: `liquibase`, `flyway`, `terraform`, `ansible`, `dbt`, `docker`, `scripts`, `monitoring`, `docs`

Example: `feat(liquibase): add alarm_history partition indexes for SRMDB`
