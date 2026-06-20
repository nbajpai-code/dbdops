# Ansible Guide — Database Configuration Management

## Overview

Ansible manages the **configuration and operational lifecycle** of DX NetOps databases, mirroring Broadcom's own Ansible-driven automation for DX NetOps upgrade and maintenance workflows.

---

## Quick Start

```bash
cd ansible

# Test connectivity to all hosts
ansible all -i inventory/dev.ini -m ping

# Setup MySQL servers
ansible-playbook playbooks/mysql-setup.yml \
  -i inventory/dev.ini \
  --ask-vault-pass \
  --check     # Dry-run first

# Setup PostgreSQL servers
ansible-playbook playbooks/postgres-setup.yml \
  -i inventory/dev.ini \
  --ask-vault-pass

# Initialize Vertica cluster (run once)
ansible-playbook playbooks/vertica-cluster-setup.yml \
  -i inventory/prod.ini \
  --ask-vault-pass \
  -v

# Backup all databases
ansible-playbook playbooks/db-backup.yml \
  -i inventory/prod.ini \
  --ask-vault-pass

# Health check all databases
ansible-playbook playbooks/db-health-check.yml \
  -i inventory/prod.ini
```

---

## Vault — Secrets Management

All passwords are stored in Ansible Vault files:

```bash
# Create encrypted vault file
ansible-vault create group_vars/mysql_servers/vault.yml

# Edit existing vault
ansible-vault edit group_vars/mysql_servers/vault.yml

# Encrypt a string (inline vault)
ansible-vault encrypt_string 'MyS3cur3P@ss!' --name 'mysql_root_password'

# Use vault password file (for CI/CD)
echo "vault_password_here" > ~/.vault_pass
chmod 600 ~/.vault_pass
ansible-playbook playbooks/mysql-setup.yml --vault-password-file ~/.vault_pass
```

**Vault file structure:**
```yaml
# group_vars/mysql_servers/vault.yml (encrypted)
vault_mysql_root_password: "SuperSecretPassword123!"
vault_srmdb_password: "SRMDBPass456!"
vault_event_manager_password: "EventMgrPass789!"
```

---

## Inventory Structure

```ini
# inventory/dev.ini
[mysql_servers]
mysql-dev-01.netops.local ansible_user=dbadmin

[postgres_servers]
postgres-dev-01.netops.local ansible_user=dbadmin

[vertica_nodes]
vertica-dev-01.netops.local ansible_user=dbadmin

[all:vars]
ansible_python_interpreter=/usr/bin/python3
ansible_ssh_common_args='-o StrictHostKeyChecking=no'
```

---

## Role Structure

```
roles/
├── mysql/
│   ├── tasks/main.yml      # Install, configure, create DBs/users
│   ├── defaults/main.yml   # Default variable values
│   ├── handlers/main.yml   # Restart handlers
│   └── templates/
│       └── my.cnf.j2       # MySQL config template
│
├── postgresql/
│   ├── tasks/main.yml
│   ├── defaults/main.yml
│   ├── handlers/main.yml
│   └── templates/
│       └── postgresql.conf.j2
│
└── vertica/
    ├── tasks/main.yml
    └── defaults/main.yml
```

---

## Playbook Descriptions

| Playbook | Purpose | Run Frequency |
|---|---|---|
| `mysql-setup.yml` | Install and configure MySQL, create databases and users | Once per new server |
| `postgres-setup.yml` | Install and configure PostgreSQL for Portal | Once per new server |
| `vertica-cluster-setup.yml` | Initialize Vertica cluster, set K-safety | Once per cluster |
| `db-backup.yml` | Backup all databases to S3 | Daily (scheduled via cron or GitHub Actions) |
| `db-health-check.yml` | Check database health, generate JSON report | Every 15 minutes |

---

## DX NetOps Context

Broadcom DX NetOps uses Ansible for:
- **Upgrade automation** — rolling upgrades of DX NetOps components
- **Database maintenance** — running `mysqlcheck`, Vertica recovery operations
- **Configuration drift** — ensuring my.cnf and postgresql.conf match expected state
- **Cluster management** — Vertica node add/remove via admintools

This repository's playbooks follow the same patterns, making it easy to integrate with existing DX NetOps Ansible automation.

---

## Idempotency

All playbooks are designed to be **idempotent** — safe to run multiple times:
- MySQL user creation uses `state: present`
- Configuration changes trigger handlers only when files change
- Database creation uses `CREATE DATABASE IF NOT EXISTS`
- Package installation uses `state: present` (not `latest`)

---

## CI/CD Integration

See `.github/workflows/liquibase-ci.yml` — the health check playbook is called as a post-deployment step. For automated Ansible runs in CI:

```yaml
- name: Run DB health check
  uses: dawidd6/action-ansible-playbook@v2
  with:
    playbook: ansible/playbooks/db-health-check.yml
    inventory: ansible/inventory/staging.ini
    vault_password: ${{ secrets.ANSIBLE_VAULT_PASSWORD }}
```
