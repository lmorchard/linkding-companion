#!/bin/sh
set -eu

if [ "${1:-cron}" = "once" ]; then
    shift || true
    exec /usr/local/bin/run-pipeline.sh "$@"
fi

if [ "${1:-cron}" != "cron" ]; then
    exec "$@"
fi

SCHEDULE="${ORCHESTRATOR_SCHEDULE:-15 * * * *}"
echo "linkding-companion orchestrator starting (schedule: $SCHEDULE)"

cat > /etc/crontabs/root <<EOF
MAILTO=""
$SCHEDULE /usr/bin/flock -n /tmp/linkding-pipeline.lock /usr/local/bin/run-pipeline.sh > /proc/1/fd/1 2> /proc/1/fd/2
EOF

exec crond -f -l 2
