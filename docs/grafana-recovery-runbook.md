# Grafana recovery runbook

Use this runbook to recover Grafana on the Compute Engine VM `lab-vm` in zone `us-central1-a` after a reboot. These steps target the VM only; they do not target the Cloud Run Grafana service. Confirm the active GCP project before running commands and substitute `<PROJECT_ID>` for the project ID. The operator needs permission to SSH to the VM and access the `lab-grafana-admin-password` Secret Manager secret.

## Root cause and current setup

The previous setup used volatile `/run/lab/admin-password`. After a reboot, that path could be recreated as an empty directory instead of the expected password file, causing Docker's bind mount to `/run/secrets/admin-password` to fail. The VM has a separate Grafana container from the Cloud Run service, so confirm that recovery commands target `lab-vm`.

The current boot configuration in `deploy/gcp-vm/startup.sh` retrieves the secret from Secret Manager at each boot and writes it to `/var/lib/lab/secrets/admin-password`. The file is owned by UID `472`, GID `0`, with mode `0400`; its parent directory `/var/lib/lab/secrets` is mode `0700`. Grafana's database is stored separately at `/var/lib/lab/grafana-data`. Keep this persistent data intact; do not remove or recreate it during recovery. Grafana may retain an older admin password in its SQLite database even when the Secret Manager value and mounted file have changed.

Never print or log the password. Do not use shell tracing (`set -x`), `cat`, or commands that display the file contents. The commands below transfer the secret directly without displaying it.

## 1. Connect to and identify the VM

Run these commands from a workstation with `gcloud` configured:

```bash
gcloud config get-value project
gcloud compute ssh lab-vm --zone=us-central1-a --project=<PROJECT_ID>
```

Run the remaining VM commands in that SSH session. Confirm the target and inspect the container and mount sources without reading the secret contents:

![Google Cloud VM instances page showing the running lab-vm instance in us-central1-a](notebooks/screenshots/05-lab-vm-instance.png)

```bash
hostname
sudo docker ps -a --filter name=grafana
sudo docker inspect grafana --format '{{range .Mounts}}{{printf "%s -> %s (type=%s)\n" .Source .Destination .Type}}{{end}}'
sudo ls -ld /var/lib/lab/secrets /var/lib/lab/secrets/admin-password
sudo stat -c '%u:%g %a %F %n' /var/lib/lab/secrets /var/lib/lab/secrets/admin-password
sudo ls -ld /var/lib/lab/grafana-data
```

Confirm the container mounts `/var/lib/lab/secrets/admin-password` at `/run/secrets/admin-password` and that the Grafana data mount maps `/var/lib/lab/grafana-data` to its data directory. The host password path must be a regular file owned by `472:0`, mode `400`, under a directory owned by UID `472` with mode `700`. If the container does not exist or mount sources differ, stop and inspect the VM deployment configuration rather than creating a container with guessed options.

## 2. Restore the secret file and start Grafana

The startup script normally retrieves the secret at each boot. If the file is absent, has incorrect ownership or permissions, or needs to be refreshed, recreate it from Secret Manager without printing its contents. If the password path is an empty directory, remove only that empty directory with `rmdir`; if it is non-empty, investigate instead of deleting it recursively.

![Google Cloud Secret Manager listing the lab-grafana-admin-password secret without exposing its value](notebooks/screenshots/06-grafana-admin-secret.png)

```bash
set -o pipefail
sudo install -d -o 472 -g 0 -m 0700 /var/lib/lab/secrets
if sudo test -d /var/lib/lab/secrets/admin-password; then
  sudo rmdir /var/lib/lab/secrets/admin-password
fi
gcloud secrets versions access latest \
  --secret=lab-grafana-admin-password \
  --project=<PROJECT_ID> | sudo tee /var/lib/lab/secrets/admin-password >/dev/null
sudo chown 472:0 /var/lib/lab/secrets/admin-password
sudo chmod 0400 /var/lib/lab/secrets/admin-password
sudo chown 472:0 /var/lib/lab/secrets
sudo chmod 0700 /var/lib/lab/secrets
sudo test -f /var/lib/lab/secrets/admin-password && sudo test ! -d /var/lib/lab/secrets/admin-password
sudo stat -c '%u:%g %a %F %n' /var/lib/lab/secrets /var/lib/lab/secrets/admin-password
sudo docker start grafana
sudo docker ps --filter name=grafana
sudo docker inspect grafana --format '{{range .Mounts}}{{printf "%s -> %s (type=%s)\n" .Source .Destination .Type}}{{end}}'
```

Starting the existing container preserves its configuration and `/var/lib/lab/grafana-data` mount. Do not use `docker rm`, remove the data directory, or start a replacement container.

## 3. Reset admin credentials if needed

If the current Secret Manager password does not authenticate, the existing SQLite database may still hold an older Grafana admin credential. Reset the database credential through Grafana's CLI, then synchronize the same new value to Secret Manager and the boot-time file. This subshell disables shell tracing, reads the password without echoing it, passes it to the container through an environment variable rather than a command argument, and clears the variable when finished.

```bash
(
  set +x
  set -euo pipefail
  read -rsp 'New Grafana password: ' NEW_PASSWORD
  printf '\n'
  export NEW_PASSWORD
  trap 'unset NEW_PASSWORD' EXIT
  sudo --preserve-env=NEW_PASSWORD docker exec -e NEW_PASSWORD grafana sh -c 'grafana cli admin reset-admin-password "$NEW_PASSWORD"' >/dev/null
  printf '%s' "$NEW_PASSWORD" | gcloud secrets versions add lab-grafana-admin-password \
    --project=<PROJECT_ID> --data-file=-
  sudo install -d -o 472 -g 0 -m 0700 /var/lib/lab/secrets
  printf '%s' "$NEW_PASSWORD" | sudo tee /var/lib/lab/secrets/admin-password >/dev/null
  sudo chown 472:0 /var/lib/lab/secrets/admin-password
  sudo chmod 0400 /var/lib/lab/secrets/admin-password
  sudo chown 472:0 /var/lib/lab/secrets
  sudo chmod 0700 /var/lib/lab/secrets
)
```

The Grafana CLI updates the credential in the database; changing only the mounted file does not reset a password already stored there. The Secret Manager update adds a new version, and the file is synchronized so the next boot uses the same credential. Do not paste the password into a command, ticket, log, or screenshot.

## 4. Open the IAP tunnel and verify login

From a workstation, in a separate terminal, start the IAP tunnel and leave it running:

```bash
gcloud compute start-iap-tunnel lab-vm 3000 \
  --local-host-port=127.0.0.1:3000 \
  --zone=us-central1-a \
  --project=<PROJECT_ID>
```

Open <http://localhost:3000>, sign in as `admin` using the current password from Secret Manager, and confirm Grafana loads the expected dashboards and notebooks. If the tunnel cannot connect, verify the VM is running, the Grafana container is healthy and listening on port 3000, and the operator has IAP TCP forwarding and VM access permissions. Stop the local tunnel with `Ctrl-C` when finished.
