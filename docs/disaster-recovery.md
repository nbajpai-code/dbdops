# Disaster Recovery Runbook — DX NetOps Databases

> **Last Updated:** 2024-01  
> **Review Cycle:** Quarterly  
> **Owner:** Database DevOps Team

---

## Overview

This runbook covers **disaster recovery procedures** for all three DX NetOps database tiers. Always test recovery procedures in staging before production use.

---

## RTO / RPO Targets

| Database | RPO | RTO | Tier |
|---|---|---|---|
| MySQL SRMDB | 1 hour | 2 hours | Critical |
| MySQL Event Manager | 1 hour | 2 hours | Critical |
| PostgreSQL Portal | 4 hours | 4 hours | Important |
| Vertica Flow Analytics | 24 hours | 8 hours | Standard |
| Vertica Metrics | 24 hours | 8 hours | Standard |

---

## MySQL SRMDB — Disaster Recovery

### Backup Strategy
- **Method:** `mysqldump` with `--single-transaction` (InnoDB hot backup)
- **Schedule:** Full backup daily at 02:00 UTC; binlog backups every 15 minutes
- **Retention:** 7 daily + 4 weekly + 12 monthly
- **Storage:** AWS S3 (`s3://netops-backups/mysql/srmdb/`)
- **Encryption:** AWS KMS (customer-managed key)

### Recovery Procedure

#### Scenario 1: Table Corruption
```bash
# 1. Identify corrupted table
mysqlcheck -u root -p --all-databases --auto-repair

# 2. If InnoDB corruption:
# Stop MySQL
sudo systemctl stop mysql

# 3. Add to my.cnf temporarily:
# innodb_force_recovery = 1  (increase up to 6 if needed)

# 4. Dump the database
mysqldump -u root -p --single-transaction srmdb > srmdb_recovery.sql

# 5. Restore my.cnf to normal, restart MySQL
sudo systemctl start mysql

# 6. Drop and recreate database
mysql -u root -p -e "DROP DATABASE srmdb; CREATE DATABASE srmdb;"
mysql -u root -p srmdb < srmdb_recovery.sql

# 7. Replay Liquibase migrations to validate state
liquibase --defaults-file=liquibase-mysql.properties status
```

#### Scenario 2: Accidental Data Deletion
```bash
# 1. Stop application writes immediately
# Contact DX NetOps team to put system in maintenance mode

# 2. Identify point-in-time from binlogs
mysqlbinlog /var/log/mysql/mysql-bin.* --start-datetime="2024-01-15 10:00:00" \
  --stop-datetime="2024-01-15 10:30:00" > incident_binlog.sql

# 3. Restore latest backup
mysql -u root -p srmdb < /backups/srmdb_20240115_020000.sql.gz | gunzip

# 4. Replay binlogs up to incident time
mysql -u root -p srmdb < incident_binlog.sql

# 5. Verify row counts
mysql -u root -p srmdb -e "SELECT COUNT(*) FROM device; SELECT COUNT(*) FROM alarm;"
```

#### Scenario 3: Complete Server Loss
```bash
# 1. Provision new MySQL server (Terraform)
cd terraform/environments/prod
terraform apply -target=module.mysql

# 2. Restore from latest S3 backup
aws s3 cp s3://netops-backups/mysql/srmdb/latest.sql.gz /tmp/
gunzip -c /tmp/latest.sql.gz | mysql -u root -p srmdb

# 3. Run Ansible to re-configure
ansible-playbook ansible/playbooks/mysql-setup.yml -i ansible/inventory/prod.ini

# 4. Validate Liquibase state matches
liquibase --defaults-file=liquibase-mysql.properties status
# Should show 0 pending changesets

# 5. Update DNS / load balancer to point to new server
```

---

## PostgreSQL Portal — Disaster Recovery

### Backup Strategy
- **Method:** `pg_dump` (custom format) + WAL archiving
- **Schedule:** Full backup daily; WAL archived continuously to S3
- **Retention:** 7 daily + 4 weekly

### Recovery Procedure

#### Scenario 1: Point-in-Time Recovery (PITR)
```bash
# 1. Stop portal application servers

# 2. Stop PostgreSQL
sudo systemctl stop postgresql

# 3. Restore base backup
aws s3 sync s3://netops-backups/postgresql/portal/base/ /var/lib/postgresql/15/main/

# 4. Create recovery.signal
touch /var/lib/postgresql/15/main/recovery.signal

# 5. Set recovery target in postgresql.conf
echo "recovery_target_time = '2024-01-15 10:29:00'" >> /etc/postgresql/15/main/postgresql.conf
echo "restore_command = 'aws s3 cp s3://netops-backups/postgresql/wal/%f %p'" >> /etc/postgresql/15/main/postgresql.conf

# 6. Start PostgreSQL (it will recover)
sudo systemctl start postgresql

# 7. Monitor recovery progress
sudo -u postgres psql -c "SELECT pg_is_in_recovery(), now() - pg_last_xact_replay_timestamp() AS lag;"

# 8. Promote when ready
sudo -u postgres psql -c "SELECT pg_promote();"
```

---

## Vertica — Disaster Recovery

### Backup Strategy
- **Method:** Vertica built-in backup (`vbr.py`) to S3 with `COPY ... TO VERTICA`
- **Note:** Vertica backup requires K-safety to be satisfied; in a degraded cluster, use `--force`

### Recovery Procedure

#### Scenario 1: Node Failure (K-safe cluster)
```bash
# 1. Check cluster status
/opt/vertica/bin/admintools -t node_state

# 2. If node is DOWN but K-safety allows continuation:
#    Production will continue operating; replace the node within 24 hours

# 3. Add replacement node
/opt/vertica/bin/admintools -t install_host --hosts=NEW_HOST_IP

# 4. Add to database
/opt/vertica/bin/admintools -t db_add_node \
  --add=NEW_HOST_IP --database=netops_flow

# 5. Rebalance data
/opt/vertica/bin/admintools -t rebalance_data --database=netops_flow
```

#### Scenario 2: Complete Cluster Loss
```bash
# 1. Provision new EC2 nodes via Terraform
cd terraform/environments/prod
terraform apply -target=module.vertica

# 2. Run Ansible to install Vertica
ansible-playbook ansible/playbooks/vertica-cluster-setup.yml -i ansible/inventory/prod.ini

# 3. Restore from backup
# On the initiator node:
/opt/vertica/bin/vbr.py --task restore \
  --config /opt/vertica/config/vbr.ini \
  --restore-point <backup-timestamp>

# 4. Verify data
vsql -d netops_flow -c "SELECT COUNT(*) FROM network_flows WHERE flow_time > NOW() - INTERVAL '7 days';"
```

---

## Communication Checklist

During any database incident:

- [ ] Notify #db-incidents Slack channel within 5 minutes
- [ ] Page on-call DBA if RTO risk > 30 minutes
- [ ] Notify DX NetOps product team if portal/monitoring affected
- [ ] Post status updates every 15 minutes during recovery
- [ ] Create post-mortem within 48 hours of resolution

---

## Post-Recovery Validation

After any recovery, run:

```bash
# 1. MySQL validation
ansible-playbook ansible/playbooks/db-health-check.yml -i inventory/prod.ini

# 2. Liquibase state check
liquibase --defaults-file=liquibase-mysql.properties status

# 3. Verify DX NetOps portal login
# 4. Verify alarm ingestion from SpectroSERVER
# 5. Verify NetOps Flow data appearing in dashboards
# 6. Run smoke tests on reporting (SRMDB → Report Manager)
```
