#!/bin/sh
# Runs the app as the unprivileged `openwa` user. The container still starts as
# root only long enough to fix ownership of the data volume, because volumes
# created by earlier (root) images would otherwise be unwritable.
set -e
if [ "$(id -u)" = "0" ]; then
  chown -R openwa:openwa /app/data
  exec gosu openwa "$@"
fi
exec "$@"
