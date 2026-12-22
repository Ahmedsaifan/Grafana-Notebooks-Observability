#!/bin/sh
set -eu

: "${DEMO_APP_TARGET:?DEMO_APP_TARGET is required}"

sed "s|${DEMO_APP_TARGET}|${DEMO_APP_TARGET}|g" /etc/prometheus/prometheus.yml.template |
  sed "s|\${DEMO_APP_TARGET}|${DEMO_APP_TARGET}|g" >/tmp/prometheus.yml

exec /bin/prometheus \
  --config.file=/tmp/prometheus.yml \
  --storage.tsdb.path=/prometheus \
  --storage.tsdb.retention.time=6h \
  --web.listen-address=0.0.0.0:9090 \
  --web.enable-lifecycle
