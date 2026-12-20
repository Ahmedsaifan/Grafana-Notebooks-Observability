# Grafana recovery runbook

Use this runbook to recover Grafana on the Compute Engine VM `lab-vm` in zone `us-central1-a` after a reboot. These steps target the VM only; they do not target the Cloud Run Grafana service. Confirm the active GCP project before running commands and substitute `<PROJECT_ID>` for the project ID. The operator needs permission to SSH to the VM and access the `lab-grafana-admin-password` Secret Manager secret.

## Root cause

`/run` is volatile and is recreated at boot. The boot setup recreated `/run/lab/admin-password` as an empty **directory** instead of the expected password **file**. Docker then failed to bind-mount that directory onto the container file path `/run/secrets/admin-password`. This can look confusing when both a `lab-vm` Grafana container and a separate Cloud Run service exist: the recovery below is specifically for the VM container.

The Grafana database is stored separately at `/var/lib/lab/grafana-data`. Keep this persistent data intact; do not remove or recreate it during recovery. Grafana may keep an older admin password in its SQLite database even after the Secret Manager value or mounted file has changed.

## 1. Connect to and identify the VM

Run these commands from a workstation with `gcloud` configured:

```bash
gcloud config get-value project
gcloud compute ssh lab-vm --zone=us-central1-a --project=<PROJECT_ID>
```

Run the remaining VM commands in that SSH session. Confirm the target and inspect the container and mount sources:

![Google Cloud VM instances page showing the running lab-vm instance in us-central1-a](notebooks/screenshots/05-lab-vm-instance.png)

```bash
hostname
sudo docker ps -a --filter name=grafana
sudo docker inspect grafana --format '{{range .Mounts}}{{printf "%s -> %s (type=%s)\n" .Source .Destination .Type}}{{end}}'
sudo ls -ld /run/lab /run/lab/admin-password
sudo ls -ld /var/lib/lab/grafana-data
```

Confirm the container's mount to `/var/lib/grafana` (or its configured Grafana data directory) comes from `/var/lib/lab/grafana-data`. The `admin-password` source must be a regular file, not a directory. If `docker inspect` says the container does not exist, stop and inspect the VM's deployment configuration rather than creating a container with guessed options.

## 2. Restore the password file and start Grafana

If `/run/lab/admin-password` is an empty directory, remove only that empty directory. `rmdir` will fail safely if it is not empty; investigate rather than recursively deleting it. Retrieve the current secret value directly into the expected file, then apply the required mode and start the existing container:

![Google Cloud Secret Manager listing the lab-grafana-admin-password secret without exposing its value](notebooks/screenshots/06-grafana-admin-secret.png)

```bash
sudo rmdir /run/lab/admin-password
set -o pipefail
gcloud secrets versions access latest \
  --secret=lab-grafana-admin-password \
  --project=<PROJECT_ID> | sudo tee /run/lab/admin-password >/dev/null
sudo chmod 644 /run/lab/admin-password
sudo test -f /run/lab/admin-password && sudo test ! -d /run/lab/admin-password
sudo docker start grafana
sudo docker ps --filter name=grafana
sudo docker inspect grafana --format '{{range .Mounts}}{{printf "%s -> %s (type=%s)\n" .Source .Destination .Type}}{{end}}'
```

If the path is missing rather than an empty directory, create its parent with `sudo install -d -m 755 /run/lab` and continue with the Secret Manager command. Do not run `rmdir` against a regular file. Starting the existing container preserves its configuration and the persistent `/var/lib/lab/grafana-data` mount; do not use `docker rm`, remove the data directory, or start a replacement container.

## 3. Reset admin credentials if needed

If the current Secret Manager password does not authenticate, the existing SQLite database may still hold an older Grafana admin credential. Set a new password through Grafana's CLI in the running container, then synchronize the same value back to Secret Manager and the volatile host file:

```bash
read -rsp 'New Grafana password: ' NEW_PASSWORD; printf '\n'
sudo docker exec grafana grafana cli admin reset-admin-password "$NEW_PASSWORD"
printf '%s' "$NEW_PASSWORD" | gcloud secrets versions add lab-grafana-admin-password \
  --project=<PROJECT_ID> --data-file=-
printf '%s' "$NEW_PASSWORD" | sudo tee /run/lab/admin-password >/dev/null
sudo chmod 644 /run/lab/admin-password
unset NEW_PASSWORD
```

Run the CLI reset from a private SSH session: the CLI receives the password as an argument, so it may briefly be visible to privileged process inspection on the VM. The command updates Grafana's database; updating the mounted file alone does not change a password already stored in that database. The commands above add a new Secret Manager version and make the boot-time file agree with the new credential.

## 4. Open the IAP tunnel and verify login

From a workstation, in a separate terminal, start the IAP tunnel and leave it running:

```bash
gcloud compute start-iap-tunnel lab-vm 3000 \
  --local-host-port=127.0.0.1:3000 \
  --zone=us-central1-a \
  --project=<PROJECT_ID>
```

Open <http://localhost:3000>, sign in as `admin` using the current password from Secret Manager, and confirm Grafana loads the expected dashboards and notebooks. If the tunnel cannot connect, verify the VM is running, the Grafana container is healthy and listening on port 3000, and the operator has IAP TCP forwarding and VM access permissions. Stop the local tunnel with `Ctrl-C` when finished.
