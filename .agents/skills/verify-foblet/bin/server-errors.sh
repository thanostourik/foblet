#!/usr/bin/env bash
# server-errors.sh <epoch seconds>: the errors logged since then by foblet.service in the feature's boxes (failures,
# fatal errors, panics), by Passbolt (PHP errors) and by the stub (panics), each starting with where it came from.
: "${VERIFY_SKILL:=$(cd "$(dirname "$0")/.." && pwd)}"
source "$VERIFY_SKILL/bin/env.sh"
since=${1:?usage: server-errors.sh <epoch seconds>}
feature=${VERIFY_SESSION:-${VERIFY_FEATURE:-manual}}
[[ -n "${VERIFY_PREFIX:-}" ]] || exit 0
for box in $(docker ps -q --filter "label=verify-foblet.run=$VERIFY_RUN_ID" --filter "label=verify-foblet.feature=$feature"); do
  name=$(docker inspect -f '{{.Name}}' "$box")
  docker exec "$box" journalctl -u foblet --no-pager -o cat --since "@$since" 2> /dev/null |
    grep -E -A 12 '^SIG[A-Z]+: |^panic: |^fatal error: |Main process exited|Failed with result|socket: ' | sed "s|^|${name#/} foblet.service: |"
done
docker logs --since "$since" "$VERIFY_PASSBOLT" 2>&1 | grep -E -A 5 '(error|critical|emergency): ' |
  grep -v -E 'EditionManager: DB unavailable' | sed 's|^|passbolt: |' | head -n 60
docker logs --since "$since" "$VERIFY_STUB" 2>&1 | grep -E -A 20 '^panic|http: panic' | sed 's|^|stub: |' | head -n 60
exit 0
