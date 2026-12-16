Scenario: S4 — Event Ticketing

# Ladin Tickets — Event Ticketing Database (PostgreSQL, schema `ticket`)

Term project, Project 03 — PostgreSQL Database Project. Individual work.

## Milestone 1 (tag `m1`)

| Item | File |
|------|------|
| Requirements document (actors, tasks, assumptions, BR1–BR12) | [docs/requirements.md](docs/requirements.md) |
| ER diagram v1 | [docs/ER.pdf](docs/ER.pdf) (PNG: [docs/ER.png](docs/ER.png)), explained in [docs/er-notes.md](docs/er-notes.md) |
| Part B2 and B3 (normalization) | [docs/normalization.md](docs/normalization.md), check script [docs/b2_lossless_check.sql](docs/b2_lossless_check.sql) |

## Milestone 2 (tag `m2`)

| Item | File |
|------|------|
| Schema with all keys and constraints | [sql/01_schema.sql](sql/01_schema.sql) |
| B1 ER→relational mapping, B4 FDs and BCNF | [docs/mapping.md](docs/mapping.md) |
| B2 negative case (lecturer issue #2) | [docs/b2_negative_case.txt](docs/b2_negative_case.txt) |
| Function `booking_total` (BR9) | [sql/02_functions.sql](sql/02_functions.sql) |
| Triggers 1–3: seat status, booking status, line price and total | [sql/03_triggers.sql](sql/03_triggers.sql) |
| Sample data (generated) | [sql/06_seed.sql](sql/06_seed.sql) from [data/generate_seed.py](data/generate_seed.py) |
| Views (5 required + updatable `v_box_office_staff` WITH CHECK OPTION) | [sql/04_views.sql](sql/04_views.sql), rejected changes shown in [sql/09_view_check_option.sql](sql/09_view_check_option.sql) |
| Queries 1–20 (business question and expected row count above each) | [sql/10_queries.sql](sql/10_queries.sql) |
| Consistency checks of the data (run by the build) | [sql/08_checks.sql](sql/08_checks.sql) |
| Negative test of the checks on an isolated fixture (lecturer issues #3, #4) | [tests/run_seat_history_fixture.sh](tests/run_seat_history_fixture.sh), output [docs/seat_history_fixture.txt](docs/seat_history_fixture.txt) |

## Final

| Item | File |
|------|------|
| Functions `seat_map`, `promo_uses_left` (and helpers `seat_label`, `check_seat_list`, `take_seat`) | [sql/02_functions.sql](sql/02_functions.sql) |
| Procedures `hold_seats`, `confirm_booking`, `check_in_ticket`, `move_booking` | [sql/02_functions.sql](sql/02_functions.sql) |
| Trigger 4 (audit of prices and contract terms, BR11); triggers 5–7 (payments BR9, refunds BR8, promo redemptions BR5) | [sql/03_triggers.sql](sql/03_triggers.sql) |
| Demo of the procedures and G1 (a failure in the middle leaves no partial change; with a promo code, seat map and promo uses unchanged: lecturer issue #5), run by the build | [sql/11_procedures_demo.sql](sql/11_procedures_demo.sql), output [docs/procedures_demo.txt](docs/procedures_demo.txt) |
| Insert-only seat history and audit log (triggers, also for the table owner) | [sql/03_triggers.sql](sql/03_triggers.sql) |
| Tests of BR1–BR12: 86 tests, every rule broken at least once and used validly, run by the build; a second check-in of a ticket is rejected and leaves the first check-in and the booking unchanged (lecturer issue #6) | [sql/20_tests.sql](sql/20_tests.sql), output [docs/tests_output.txt](docs/tests_output.txt) |
| Security: 7 NOLOGIN roles, 2 login users, nothing for PUBLIC, column privileges on contract terms (BR12), SECURITY DEFINER procedures and trigger functions with `search_path = ticket, pg_temp` | [sql/05_security.sql](sql/05_security.sql), view `v_audit_log` in [sql/04_views.sql](sql/04_views.sql) |
| Security tests: allowed and denied actions per role with `SET ROLE` (49 checks) and the privilege matrix | [sql/21_security_tests.sql](sql/21_security_tests.sql), output [docs/security_tests.txt](docs/security_tests.txt) |
| Performance data: the archived 2025 season, 342,456 extra `seat_status_history` rows (not part of the build) | [perf/generate_perf_data.sql](perf/generate_perf_data.sql) |
| Indexes (FK, composite, partial, expression) with `EXPLAIN (ANALYZE, BUFFERS)` before and after, and an index the planner rightly does not use | [sql/07_indexes.sql](sql/07_indexes.sql), output [docs/explain_output.txt](docs/explain_output.txt) |
| Concurrency experiments G2.1–G2.4 (lost update and two fixes, repeatable read, deadlock and lock order, promo-code write skew), two `psql` sessions each | [concurrency/](concurrency/), real output in [concurrency/output/](concurrency/output/) |
| ER diagram v2 (attributes generated from the built schema) | [docs/ER.pdf](docs/ER.pdf), source [docs/ER.dot](docs/ER.dot) from [docs/make_er_dot.py](docs/make_er_dot.py) |
| Report (requirements, ER, mapping, normalization, BR enforcement, design decisions, queries, EXPLAIN, concurrency timelines, privilege matrix, limitations, AI tools) | [docs/REPORT.pdf](docs/REPORT.pdf), source [docs/report/report.html](docs/report/report.html) |
| Demo video (≤ 8 min) | link: *to be added* |

## Build

Requirements: PostgreSQL 16 or 17 with `psql` on the PATH.

```bash
./build.sh              # builds into database "ticketing" (created if missing)
./build.sh my_database  # or into another database
```

`build.sh` runs every file below with `psql -v ON_ERROR_STOP=1`, so it stops at the first error.
It first runs `sql/00_reset.sql`, which drops only the `ticket` schema and the project roles,
so the build can be repeated on the same database. The build user must be a superuser (it
creates the roles and makes `ticket_admin` the owner of the SECURITY DEFINER routines).
Roles belong to the whole cluster: a project role still used by another database (for example
the test fixture `ticketing_fixture`) is kept and reused instead of dropped.

The two login users get no password; to try them, set one as a superuser (`\password demo_door`)
or rely on local trust authentication, then e.g. `psql -U demo_door -d ticketing`.

| Order | File | Content |
|-------|------|---------|
| 0 | `sql/00_reset.sql` | drop schema `ticket` and project roles; database timezone and English messages |
| 1 | `sql/01_schema.sql` | types, domains, tables, keys and constraints |
| 2 | `sql/02_functions.sql` | functions (`booking_total`, `seat_map`, `promo_uses_left`) and procedures (`hold_seats`, `confirm_booking`, `check_in_ticket`, `move_booking`) |
| 3 | `sql/03_triggers.sql` | triggers 1–7 (seat status, booking status, line price and total, audit, payments, refunds, promo redemptions) |
| 4 | `sql/04_views.sql` | views: `v_seat_availability`, `v_open_bookings`, `v_monthly_sales`, `v_booking_balance`, `v_organizer_directory` (no contract terms), updatable `v_box_office_staff` |
| 5 | `sql/05_security.sql` | 7 group roles, 2 login users (`demo_box_office`, `demo_door`), least-privilege grants, SECURITY DEFINER routines |
| 6 | `sql/06_seed.sql` | sample data for 2026 (generated by `python3 data/generate_seed.py`, fixed random seed): reference data and ~1,400 bookings with payments, refunds, promo codes and check-ins, all inserted through the triggers |
| 7 | `sql/07_indexes.sql` | indexes (the EXPLAIN experiments run only with `-v explain=1`, see below) |
| 8 | `sql/08_checks.sql` | consistency checks of the stored data (totals, payments, refunds, seat history, times); the build fails if one breaks |
| 9 | `sql/09_view_check_option.sql` | updates through `v_box_office_staff`: allowed ones, and the ones WITH CHECK OPTION rejects (all rolled back) |
| 11 | `sql/11_procedures_demo.sql` | the procedures on two performances created for the demo (starting 2 hours and 1 day from now), the audit trigger, and G1: `hold_seats` and `move_booking` failing in the middle leave nothing behind, also the seat map and promo uses (all rolled back) |
| 20 | `sql/20_tests.sql` | tests of BR1–BR12 (breaking and valid operations); a failed test stops the build (rolled back) |
| 21 | `sql/21_security_tests.sql` | allowed and denied actions of every role and login user with `SET ROLE`, privilege matrix (rolled back) |

The checks themselves are tested by `tests/run_seat_history_fixture.sh`: it builds a separate
database `ticketing_fixture` with 4 seats and 2 performances (seat A-1 held in both), breaks
the seat history row of P-9001 seat PAR A-1 and expects the checks to fail with exactly check 6
(BR6), never with "sample data too small". It also checks the keys the failure names: exactly
P-9001 PAR A-1 (with its performance and seat ids), never P-9002 or another seat.

## Performance data and indexes

The index experiments need the performance data. It is not part of the build (the build must stay fast):

```bash
./build.sh
psql -d ticketing -f perf/generate_perf_data.sql          # about 1 minute
psql -d ticketing -v explain=1 -f sql/07_indexes.sql      # EXPLAIN before / after every index
```

With `-v explain=1` each experiment drops its index, runs `ANALYZE`, shows the plan before, creates the
index and shows the plan after. Run `./build.sh` again to go back to the normal sample data.

## Concurrency experiments

Each experiment runs two real `psql` sessions (`concurrency/g2_N_session_a.sql` and `..._b.sql`) in a
separate database `ticketing_lab` (the experiments commit changes and some switch the triggers off to
show the anomaly, so they never touch `ticketing`):

```bash
concurrency/run_experiment.sh 1     # G2.1 lost update, fixed with FOR UPDATE and with an atomic UPDATE
concurrency/run_experiment.sh 2     # G2.2 the same under REPEATABLE READ
concurrency/run_experiment.sh 3     # G2.3 deadlock, then locking in seat_id order
concurrency/run_experiment.sh 4     # G2.4 write skew on the last use of a promo code
concurrency/run_experiment.sh all
```

The script builds `ticketing_lab`, loads `concurrency/g2_setup.sql` and starts both sessions at the same
moment; every step waits for a fixed time after the common start, so the steps interleave the same way on
every run. The output goes to `concurrency/output/`. The timelines are in the report.

Run the queries after the build (they are not part of it):

```bash
psql -d ticketing -f sql/10_queries.sql
```

Row counts of the queries on the sample data (also written above each query):

| Query | 1 | 2 | 3a / 3b | 4 | 5 | 6 | 7 | 8 | 9 | 10 |
|-------|---|---|---------|---|---|---|---|---|---|----|
| Rows | 40 | 4 | 55 / 55 | 12 | 18 | 2 | 19 | 0 | 9 | 160 |

| Query | 11 | 12 | 13 | 14 | 15 | 16 | 17 | 18 | 19 | 20 |
|-------|----|----|----|----|----|----|----|----|----|----|
| Rows | 35 | 1 | 12 | 1 | 11 | 19 | 12 | 40 | 146 | 235 |

Query 8 is a consistency check and must return 0 rows.

## Layout

```
README.md
build.sh
concurrency/  G2 experiments: session scripts, runner, setup, real output
data/         sample-data generator (writes sql/06_seed.sql)
docs/         requirements, ER diagram, normalization, mapping, report, test outputs
perf/         performance data for the index experiments
sql/          reset, schema, functions, triggers, views, security, seed, indexes, queries, tests
tests/        test fixtures and scripts
```

## Author
Musab Alperen Başol
