# Flyway — DX NetOps Database Migration Guide

Flyway is the **SQL-first alternative** migration tool in this repository. Use it when you prefer raw SQL scripts without XML/YAML overhead.

## Quick Start

```bash
# MySQL SRMDB
cd flyway/mysql
flyway -configFiles=flyway.conf info
flyway -configFiles=flyway.conf validate
flyway -configFiles=flyway.conf migrate

# PostgreSQL Portal
cd flyway/postgresql
flyway -configFiles=flyway.conf migrate
```

## Naming Conventions

| Type | Pattern | Example |
|---|---|---|
| Versioned | `V{N}__{Description}.sql` | `V1__Create_SRMDB_Schema.sql` |
| Repeatable | `R__{Description}.sql` | `R__Create_Reporting_Views.sql` |
| Undo (Teams) | `U{N}__{Description}.sql` | `U2__Undo_Event_Tables.sql` |

**Rules:** Double underscore (`__`), never modify applied versioned migrations.

## Docker Usage

```bash
# Run Flyway against local Docker MySQL
docker run --rm \
  --network host \
  -v $(pwd)/mysql:/flyway/sql \
  flyway/flyway:10 \
  -url=jdbc:mysql://localhost:3306/srmdb \
  -user=srmdb_admin \
  -password=srmdb_pass123 \
  migrate
```

## See Also
- [Full Flyway Guide](../docs/flyway-guide.md)
- [Liquibase](../liquibase/) — Feature-rich alternative with rollback support
