Scenario: S4 — Event Ticketing

# Ladin Tickets — Event Ticketing Database (PostgreSQL, schema `ticket`)

Term project, Project 03 — PostgreSQL Database Project. Individual work.

## Milestone 1 (tag `m1`)

| Item | File |
|------|------|
| Requirements document (actors, tasks, assumptions, BR1–BR12) | [docs/requirements.md](docs/requirements.md) |
| ER diagram v1 | [docs/ER.pdf](docs/ER.pdf) (PNG: [docs/ER.png](docs/ER.png)), explained in [docs/er-notes.md](docs/er-notes.md) |
| Part B2 and B3 (normalization) | [docs/normalization.md](docs/normalization.md), check script [docs/b2_lossless_check.sql](docs/b2_lossless_check.sql) |

## Milestone 2 (in progress)

| Item | File |
|------|------|
| Schema with all keys and constraints | [sql/01_schema.sql](sql/01_schema.sql) |
| B1 ER→relational mapping, B4 FDs and BCNF | [docs/mapping.md](docs/mapping.md) |
| B2 negative case (lecturer issue #2) | [docs/b2_negative_case.txt](docs/b2_negative_case.txt) |

## Build

Requirements: PostgreSQL 16 or 17 with `psql` on the PATH.

```bash
./build.sh              # builds into database "ticketing" (created if missing)
./build.sh my_database  # or into another database
```

`build.sh` runs every file below with `psql -v ON_ERROR_STOP=1`, so it stops at the first error.
It first runs `sql/00_reset.sql`, which drops only the `ticket` schema and the project roles,
so the build can be repeated on the same database.

| Order | File | Content |
|-------|------|---------|
| 0 | `sql/00_reset.sql` | drop schema `ticket` and project roles; database timezone and English messages |
| 1 | `sql/01_schema.sql` | types, domains, tables, keys and constraints |
| 2 | `sql/02_functions.sql` | functions |
| 3 | `sql/03_triggers.sql` | triggers |
| 4 | `sql/04_views.sql` | views |
| 5 | `sql/05_security.sql` | roles and privileges |
| 6 | `sql/06_seed.sql` | sample data for 2026 |
| 7 | `sql/07_indexes.sql` | indexes |

## Layout

```
README.md
build.sh
docs/    requirements, ER diagram, normalization, mapping, plan
sql/     reset, schema, functions, triggers, views, security, seed, indexes, queries
```

## Author
Musab Alperen Başol
