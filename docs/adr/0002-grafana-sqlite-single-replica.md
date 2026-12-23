# ADR 0002: Grafana on SQLite, single instance, notebooks exported to Git

**Status:** accepted for the lab; revisit for anything shared

**Context.** Grafana keeps users, sessions, dashboards and Notebooks in its database. The default is SQLite. Notebooks are public preview, cannot be stored in folders, and have no documented recovery after deletion.

**Decision.** One Grafana container with SQLite on the VM's persistent disk (`/var/lib/lab/grafana-data`). Notebooks are exported to JSON with `scripts/export-notebooks.sh` and can be recreated with `deploy/gcp-vm/seed-notebooks.sh`, so Git is the durable record.

**Consequences.**
- Cheap and simple; not highly available.
- **Do not run more than one Grafana instance on SQLite.** Each instance would have its own database, so sessions are not shared and users are logged out when requests move between instances. To run several instances, move to an external Postgres (`GF_DATABASE_*`).
- `deploy/gcp-vm/teardown-vm.sh --yes` deletes the disk and the database with it: export first.
- Never commit the database file (`grafana.db` or any backup of it): it holds users and sessions.
