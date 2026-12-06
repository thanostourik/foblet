#!/usr/bin/env bash
# observe.sh <path>: save the state of the feature's boxes for a failed step: foblet status, the service's state and its
# last journal lines, and the config file.
: "${VERIFY_SKILL:=$(cd "$(dirname "$0")/.." && pwd)}"
source "$VERIFY_SKILL/bin/env.sh"
out=${1:?usage: observe.sh <path>}
feature=${VERIFY_SESSION:-${VERIFY_FEATURE:-manual}}
{
  for box in $(docker ps -q --filter "label=verify-foblet.run=$VERIFY_RUN_ID" --filter "label=verify-foblet.feature=$feature"); do
    name=$(docker inspect -f '{{.Name}}' "$box")
    echo "== box ${name#/}"
    echo "-- foblet status (as dev)"
    docker exec -u dev "$box" foblet status 2>&1
    echo "-- systemctl status foblet"
    docker exec "$box" systemctl status foblet --no-pager -n 0 2>&1
    echo "-- journal of foblet.service"
    docker exec "$box" journalctl -u foblet --no-pager -n 40 2>&1
    echo "-- /etc/foblet/foblet.toml"
    docker exec "$box" cat /etc/foblet/foblet.toml 2>&1
  done
} > "$out"
