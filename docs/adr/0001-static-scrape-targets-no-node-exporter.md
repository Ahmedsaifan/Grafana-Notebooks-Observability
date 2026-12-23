# ADR 0001: Static scrape targets, no node-exporter

**Status:** accepted

**Context.** Prometheus can discover targets dynamically or read them from fixed names. The lab has exactly two: Prometheus itself and `demo-app`. node-exporter would add a fourth container and a privileged view of the host (host network, host PID, host mounts) on a VM that has about 1 GB of RAM.

**Decision.** Prometheus scrapes fixed container names on the `lab` Docker network (`demo-app:8080` and itself). There is no service discovery and no node-exporter.

**Consequences.**
- Smaller attack surface and less memory use; the Prometheus container needs no access to the Docker socket.
- Adding a target means editing `deploy/gcp-vm/prometheus/prometheus.yml` and rebuilding the Prometheus image.
- No host-level metrics (CPU, disk, network of the VM). Container restarts are observed with `changes(process_start_time_seconds)`, and memory with `process_resident_memory_bytes` against `demo_app_memory_limit_bytes`.
