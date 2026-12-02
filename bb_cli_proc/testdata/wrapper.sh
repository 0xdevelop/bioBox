#!/bin/bash

set -eu
if [[ "${1:-}" == "ok" ]]; then
  echo wrapper-ok
  exit 0
fi
bash "$CHILD_SCRIPT" &
child_pid=$!
echo "$child_pid" > "$CHILD_PID_FILE.wait"
wait "$child_pid"
