# ADR 0002: Grafana on SQLite, single replica, notebooks exported to Git

**Status:** accepted for the lab; revisit for anything shared

**Context.** Grafana keeps users, sessions, dashboards and Notebooks in its database. The default is SQLite. Notebooks are public preview, cannot be stored in folders, and have no documented recovery after deletion.

**Decision.** One Grafana replica with SQLite on a KMS-encrypted PersistentVolume, `Recreate` rollout. Notebooks are exported to JSON with `scripts/export-notebooks.sh` and committed, so Git is the durable record.

**Consequences.**
- Cheap and simple; not highly available.
- **Do not run more than one Grafana instance on SQLite.** Each instance would have its own database, so sessions are not shared and users are logged out when requests move between instances. The same applies to Cloud Run, where the database is also wiped whenever an instance restarts or scales to zero. To run several instances, move to an external Postgres (`GF_DATABASE_*`).
- Teardown destroys the volume: export first.
