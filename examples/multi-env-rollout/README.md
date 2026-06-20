# Multi-Environment Rollout Strategy

## Overview

This guide describes how to safely promote database changes from **Development → Staging → Production** in a DX NetOps environment, minimizing risk and ensuring rollback capability at every stage.

---

## Pipeline Architecture

```
Developer
    │
    ├── git commit -m "feat: add alarm_category index"
    │
    ▼
┌─────────────────────────────────────────────────────────┐
│  GitHub Actions CI                                       │
│                                                         │
│  1. liquibase validate ──────── PR Check                │
│  2. liquibase update (Docker)── Integration Test        │
│  3. terraform validate ──────── IaC Check               │
│  4. dbt parse ───────────────── Analytics Check         │
└──────────────────────────────┬──────────────────────────┘
                               │ PR Approved + Merged
                               ▼
                    ┌─────────────────┐
                    │   DEV (auto)    │
                    │ liquibase update│
                    │ terraform apply │
                    └────────┬────────┘
                             │ QA Sign-off
                             │ (Manual approval gate)
                             ▼
                    ┌─────────────────┐
                    │ STAGING (manual)│
                    │ liquibase update│
                    │ terraform apply │
                    └────────┬────────┘
                             │ Change Window Approved
                             │ (Manual approval gate)
                             ▼
                    ┌─────────────────┐
                    │  PROD (manual)  │
                    │ liquibase tag   │  ← Tag BEFORE update
                    │ liquibase update│
                    │ Verify + Monitor│
                    └─────────────────┘
```

---

## Pre-Deployment Checklist

### Before ANY Deployment
- [ ] Changeset validated locally (`liquibase validate`)
- [ ] Changeset tested against Docker environment
- [ ] Rollback tested locally (`liquibase rollbackCount 1`)
- [ ] PR reviewed and approved by at least one DBA

### Before Staging Deployment
- [ ] DEV deployment successful and stable for 24+ hours
- [ ] No open incidents in DEV related to this change
- [ ] QA team sign-off

### Before Production Deployment
- [ ] Staging deployment successful and stable for 48+ hours
- [ ] Change window booked (recommended: Tuesday-Thursday 02:00-04:00 UTC)
- [ ] On-call DBA available for 2 hours post-deployment
- [ ] Rollback plan tested in staging

---

## Deployment Commands

### Tagging Before Production
```bash
# ALWAYS tag before deploying to production
liquibase --defaults-file=liquibase-mysql.properties \
  tag "pre-deploy-$(date +%Y%m%d-%H%M%S)"

# Then deploy
liquibase --defaults-file=liquibase-mysql.properties \
  update --contexts=prod
```

### Rolling Back
```bash
# Roll back to last known good tag
liquibase --defaults-file=liquibase-mysql.properties \
  rollback "pre-deploy-20240115-020000"

# Or roll back N changesets
liquibase --defaults-file=liquibase-mysql.properties \
  rollbackCount 3
```

### Checking Status
```bash
# What's been applied?
liquibase --defaults-file=liquibase-mysql.properties history

# What's pending?
liquibase --defaults-file=liquibase-mysql.properties status --verbose
```

---

## Environment-Specific Contexts

Use Liquibase contexts to target specific environments:

```sql
-- changeset author:001-seed-dev-devices context:dev
INSERT INTO device (hostname, ip_address, device_type) VALUES
    ('dev-router-01', '10.0.0.1', 'Router'),
    ('dev-switch-01', '10.0.0.2', 'Switch');

-- rollback DELETE FROM device WHERE hostname LIKE 'dev-%';
```

```bash
# Deploy only 'dev' context changesets
liquibase update --contexts=dev

# Deploy 'prod' context + shared (no context) changesets
liquibase update --contexts=prod

# Deploy EVERYTHING (use for schema, not data)
liquibase update
```

---

## Post-Deployment Verification

```bash
#!/bin/bash
# post-deploy-verify.sh — Run after each environment deployment

ENV=${1:-dev}
PROPERTIES="liquibase-${ENV}.properties"

echo "=== Post-Deployment Verification: $ENV ==="

# 1. Check Liquibase status (should show 0 pending)
echo "--- Liquibase Status ---"
liquibase --defaults-file="$PROPERTIES" status
PENDING=$(liquibase --defaults-file="$PROPERTIES" status 2>&1 | grep "changesets" | grep -v "0 ")
if [ -n "$PENDING" ]; then
  echo "ERROR: Pending changesets detected!"
  exit 1
fi

# 2. Run Ansible health check
echo "--- DB Health Check ---"
ansible-playbook ansible/playbooks/db-health-check.yml \
  -i "ansible/inventory/${ENV}.ini" \
  --extra-vars "env=$ENV"

# 3. Verify key table counts make sense
echo "--- Table Sanity Check ---"
mysql -h "$DB_HOST" -u "$DB_USER" -p"$DB_PASS" srmdb <<'EOF'
SELECT 'device'        AS table_name, COUNT(*) AS row_count FROM device
UNION ALL
SELECT 'alarm'         AS table_name, COUNT(*) AS row_count FROM alarm
UNION ALL
SELECT 'alarm_history' AS table_name, COUNT(*) AS row_count FROM alarm_history;
EOF

echo "=== Verification Complete ==="
```

---

## Rollback Decision Tree

```
Deployment Applied
       │
       ├── Smoke tests pass? ──YES──► Monitor for 30 minutes
       │                              │
       │                              ├── All good? ──► Done ✓
       │                              │
       │                              └── Issue found? ──► Rollback
       │
       └── Smoke tests FAIL? ──────────────► Immediate Rollback
                                              │
                                              ▼
                                    liquibase rollback <tag>
                                    Notify on-call team
                                    Create incident ticket
                                    Post-mortem within 48h
```
