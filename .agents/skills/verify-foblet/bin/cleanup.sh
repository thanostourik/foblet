#!/usr/bin/env bash
# cleanup.sh: remove everything the run created (its containers, boxes included, and its network, all labeled
# verify-foblet.run=<run id>, and its folder .cache/run/<run id>), then check that none of it remains. The box image,
# the builds and the release key under .cache/ are build cache shared by runs, and stay.
set -uo pipefail
: "${VERIFY_SKILL:=$(cd "$(dirname "$0")/.." && pwd)}"
: "${VERIFY_RUN_ID:=$(cat "$VERIFY_SKILL/.cache/run-id" 2> /dev/null)}"
[[ -n "$VERIFY_RUN_ID" ]] || exit 0
run=$VERIFY_SKILL/.cache/run/$VERIFY_RUN_ID
label=verify-foblet.run=$VERIFY_RUN_ID
mapfile -t containers < <(docker ps -aq --filter "label=$label")
((${#containers[@]} == 0)) || docker rm -f -v "${containers[@]}" > /dev/null
mapfile -t networks < <(docker network ls -q --filter "label=$label")
((${#networks[@]} == 0)) || docker network rm "${networks[@]}" > /dev/null
left_containers=$(docker ps -aq --filter "label=$label")
left_networks=$(docker network ls -q --filter "label=$label")
if [[ -n "$left_containers$left_networks" ]]; then
  echo "cleanup.sh: still there after removal: containers [$left_containers] networks [$left_networks]; remove them with docker rm -f / docker network rm" >&2
  exit 1
fi
if [[ -d "$run" ]]; then
  rm -rf "$run" 2> /dev/null || docker run --rm -v "$VERIFY_SKILL/.cache/run:/r" ubuntu:26.04 rm -rf "/r/$VERIFY_RUN_ID"
fi
[[ ! -e "$run" ]] || { echo "cleanup.sh: could not remove $run" >&2; exit 1; }
