# Verification checklist: Grafana 13.3 Notebooks caveats

A pass/fail matrix for the behaviours that matter when you use Notebooks for incident work. Notebooks are a **public-preview** feature (limited support, may change), so verify on the build you run instead of trusting a document, including this one.

How to read it: each test has a **documented behaviour** (from the Grafana 13.3 Notebooks docs, where the docs address it) and an **expected result**. Where the docs say nothing, the test is marked **UNDOCUMENTED**: you are discovering the behaviour, so record what you observe.

## Test record

| | |
|---|---|
| Date (UTC) | |
| Tester | |
| Grafana version | 13.3.0 |
| Environment | GCP e2-micro VM `lab-vm` |
| Prometheus retention | 24h (`--storage.tsdb.retention.time` in `deploy/gcp-vm/startup.sh`) |

## Summary matrix

Mark one box per row after running the test.

| ID | Caveat | Basis | Result |
|---|---|---|---|
| T1 | A locked absolute time range does **not** snapshot results; panels go empty after Prometheus retention expires | Documented | ☐ PASS ☐ FAIL |
| T1b | The notebook-level time range persists across reload | UNDOCUMENTED | ☐ PASS ☐ FAIL |
| T2a | An unauthenticated visitor with the link sees nothing | Documented | ☐ PASS ☐ FAIL |
| T2b | A user without org membership cannot open the link | Documented | ☐ PASS ☐ FAIL |
| T2c | A same-org Viewer can open it and query the data source (OSS default) | Documented | ☐ PASS ☐ FAIL |
| T2d | API access follows permissions (403 without them, 403 when toggle off) | Documented | ☐ PASS ☐ FAIL |
| T2e | A Viewer cannot edit or delete | Documented | ☐ PASS ☐ FAIL |
| T3a | Markdown export renders panels as JSON code blocks, not charts | Documented | ☐ PASS ☐ FAIL |
| T3b | Exported JSON keeps the PromQL text and contains no credentials | Partly documented | ☐ PASS ☐ FAIL |
| T3c | PDF export is unavailable without an image renderer | Documented | ☐ PASS ☐ FAIL |
| T4a | Auto-save status moves Unsaved, Saving, Saved | Documented | ☐ PASS ☐ FAIL |
| T4b | A failed save is visible and can be retried; no silent loss | Documented | ☐ PASS ☐ FAIL |
| T4c | Two editors on one notebook: observe conflict handling | UNDOCUMENTED | ☐ PASS ☐ FAIL |
| T4d | Delete is permanent (no undo, no restore) | Documented | ☐ PASS ☐ FAIL |
| T4e | The export script can recreate a deleted notebook | Our mitigation | ☐ PASS ☐ FAIL |
| T4f | A notebook survives a Grafana container restart (VM disk) | Our design | ☐ PASS ☐ FAIL |

Scoring: for a test with an **expected** result, PASS means the observed behaviour matches. For an UNDOCUMENTED test, PASS means you observed and **recorded** the behaviour and your runbook accounts for it; a behaviour you dislike (for example last-write-wins) is still a recorded PASS, plus a runbook rule.

---

## Preparation

1. VM up, four containers running (`docs/gcp-vm-lab.md`), IAP tunnel open on `localhost:3000`.
2. Three Grafana users in the same org: `tester-admin` (Admin), `tester-editor` (Editor), `tester-viewer` (Viewer). A fourth user, `outsider`, in a **different** org (or no org membership).
3. A service account token with Viewer role, saved as `GRAFANA_TOKEN`.
4. Run an incident (`deploy/gcp-vm/vm-incident.sh B --duration 120`) and build a short notebook, `verify-nb`, with: a text cell, two panels (5xx ratio and p95 latency), absolute time range set to the incident window, both panels locked.

---

## T1: Time lock does not snapshot results

**Documented:** a locked range fixes the window; it does not save a snapshot of query results. Absolute times preserve a fixed investigation window.

**Why it matters:** the evidence panels in a postmortem go blank once Prometheus drops the data, even though the notebook still shows the old time range.

**Timing:** Prometheus deletes whole TSDB blocks (about 2 hours each), and only when a block's end is older than the retention. Expect data to disappear between `retention` and roughly `retention + a few hours` after the incident. For a same-day test, temporarily lower the retention flag in `deploy/gcp-vm/startup.sh` to `2h`, re-run the startup script on the VM, run the incident, and check back after about 5 hours. With the default 24h, check the next day.

| Step | Action | Expected |
|---|---|---|
| 1 | Right after the incident, open `verify-nb` | Both panels show data; the locked range is displayed above them |
| 2 | Note the incident window and the current time | |
| 3 | After retention expiry, reopen the notebook | Locked range label unchanged; panels show **no data** |
| 4 | Query the same window in Explore | No data either (confirms the data, not the notebook, is gone) |
| 5 | Check the text cells | Your written observations and numbers are still there |

**PASS:** panels are empty while the locked range is intact, and text cells survive. **FAIL:** old data still renders (something is caching or snapshotting; investigate and document it).

**Runbook consequence:** capture screenshots and key numbers while the data exists (Step 3 of the template).

### T1b: Notebook-level time range persistence (UNDOCUMENTED)

| Step | Action | Expected |
|---|---|---|
| 1 | Set the toolbar range to an absolute window, wait for **Saved** | |
| 2 | Reload the page, then open the notebook from a different browser | Record whether the toolbar range is restored |

Record: ☐ persisted ☐ reset to default. If it resets, the template's text cell holding the window (Step 2) is the source of truth.

---

## T2: Shared links grant no extra access

**Documented:** a shared link does not grant access. A recipient needs permission to view the notebook **and** to query the data sources its panels use. By default Viewers can read notebooks; Editors and Admins can create, edit and delete.

**OSS caveat:** per-data-source permissions are an Enterprise capability, so in a single-org OSS install every user who can log in can usually query every data source. T2c checks this on your instance. It is the documented default, not a defect, but it means "viewer can see Prometheus data" is by design in OSS.

| ID | Step | Expected |
|---|---|---|
| T2a | Copy the notebook URL. In a private window (not logged in) open it | Redirected to login; no notebook content or data |
| T2b | Log in as `outsider` (different org / no membership), open the URL | Access denied or not found; no data |
| T2c | Log in as `tester-viewer`, open the URL | Notebook opens read-only; panels load data. Record whether it matches the OSS caveat above |
| T2d | `curl -H "Authorization: Bearer $GRAFANA_TOKEN" $URL/apis/dashboard.grafana.app/v2beta1/namespaces/default/notebooks` with (i) the Viewer token, (ii) no token, (iii) after turning `dashboard.notebooks` off | (i) 200; (ii) 401/403; (iii) 403 |
| T2e | As `tester-viewer`: try to edit a cell and to delete the notebook (UI and `DELETE` via API) | Edit and delete controls unavailable; API returns 403 |

**PASS:** all rows match. **FAIL:** any case where the link or token reveals content or data to someone who should not have it. Stop and record the exact request.

**Runbook consequence:** never treat "I sent them the link" as granting access; grant the role. Do not paste secrets into text cells, because every notebook reader sees them.

---

## T3: Markdown export is not a chart export

**Documented:** a Markdown export (copy or `.md` download) turns each panel into a JSON code block with query details (`refId`, data source, type, query), not a visualization. PDF export keeps rendered visualizations but needs a compatible image renderer.

| ID | Step | Expected |
|---|---|---|
| T3a | Export `verify-nb` as Markdown and open the file | Text cells as Markdown; each panel as a JSON block; no images or chart data |
| T3b | In the export, find the PromQL; then `grep -iE "password|token|secret|authorization" export.md` | PromQL text present and copyable; grep finds nothing sensitive |
| T3c | Look for a PDF export option | Unavailable or disabled with a message (this stack ships no image renderer) |

**PASS:** matches. **FAIL:** export contains credentials (stop, record, do not commit it), or panels render as images (then update the template, which currently tells engineers to take screenshots).

**Runbook consequence:** screenshots of key panels go to `docs/postmortems/assets/`; the exported Markdown is the written record plus reproducible queries.

---

## T4: Auto-save, failure and delete during shift hand-off

**Documented:** changes save automatically, including undo and redo; the status shows Unsaved changes, Saving, Saved or Save failed, and a failed save should be retried before you leave the page. A deleted notebook cannot be restored with undo or redo, and the docs describe no other recovery. Concurrent editing and version history are not addressed.

| ID | Step | Expected |
|---|---|---|
| T4a | Edit a text cell and watch the status indicator | Unsaved changes, then Saving, then Saved |
| T4b | Stop the IAP tunnel (or set the browser to offline), edit a cell | Status becomes **Save failed**; a Retry is offered. Restart the tunnel, retry | Retry succeeds; reload shows the edit. Record what happens if you close the tab while Save failed |
| T4c | UNDOCUMENTED: `tester-editor` and `tester-admin` open the same notebook and each edit a **different** cell, then the **same** cell, saving in turn | Record: last write wins / conflict message / merge. Check whether the first editor's work disappears silently |
| T4d | `tester-editor` deletes `verify-nb`. Try undo, look for a trash or restore option, reload the list | Gone; no undo; no restore option; a `GET` for it returns 404 |
| T4e | With an export taken before T4d, recreate the notebook from it (`POST` to the notebooks endpoint with the exported JSON) | The notebook reappears with the same cells and panels. **Unverified:** the API may reject server-managed fields (`resourceVersion`, `uid`, `creationTimestamp`); if so, remove them from the JSON and record that as the result |
| T4f | On the VM run `sudo docker restart grafana`, wait until `docker ps` shows it healthy | The notebook is still there (data is in `/var/lib/lab/grafana-data`) |

**PASS:** T4b shows no silent loss; T4d and T4e match; T4f survives. T4c is recorded either way.

**Runbook rules that follow**

1. One editor per notebook at a time, announced in the hand-off channel (T4c, whatever you observe).
2. Do not hand off while the status is anything but **Saved**.
3. Export before every hand-off and before any deletion: `./scripts/export-notebooks.sh`.
4. Deleting is permanent; export first (T4d).
5. `deploy/gcp-vm/teardown-vm.sh --yes` deletes the disk, so export first (T4f).

---

## Result summary (fill in after the run)

| Area | Outcome | Action needed |
|---|---|---|
| Time lock vs retention | | |
| Sharing and permissions | | |
| Markdown export | | |
| Auto-save and delete | | |

Open questions to raise or re-test after upgrading Grafana: notebook-level time range persistence (T1b), concurrent editing (T4c), and any recovery option for deleted notebooks.
