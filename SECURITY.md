# SECURITY.md

# Security Policy

## Supported Versions

This is a reference/resource repository. Security fixes are applied to the `main` branch only.

## Reporting a Vulnerability

If you discover a security vulnerability (e.g., a committed secret, insecure SQL pattern, or insecure Terraform config), please **do not** open a public GitHub issue.

Instead, email: **security@[your-org].com**

We will respond within 48 hours.

## Security Best Practices in This Repository

### Never Commit Secrets
- All `.properties` files with real credentials are in `.gitignore`
- Use `*.properties.template` patterns for configuration templates
- Terraform passwords should always use `TF_VAR_` environment variables or AWS Secrets Manager
- Ansible passwords must always use `ansible-vault`

### Database Security
- All MySQL users created with least-privilege principles (see Ansible roles)
- PostgreSQL: `pg_hba.conf` configured for MD5/scram-sha-256 authentication
- Vertica: TLS enabled for client connections in production configs
- No `root` or superuser credentials in application-facing config

### CI/CD Secrets
- All workflow secrets stored as GitHub Actions Secrets (never in workflow YAML files)
- Vault passwords stored in GitHub Environments with required reviewers for prod

### SQL Injection Prevention
- All Liquibase/Flyway migrations are parameterized where applicable
- Application-layer queries should use prepared statements (documented in each guide)
