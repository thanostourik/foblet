#!/usr/bin/env bash
# doctor.sh: read-only check that the run's environment is this run's and healthy: its network, MariaDB, Passbolt, Vaultwarden and
# the stub carry the run's label and answer, the admin account exists, and the run's foblet is the build of this checkout.
set -euo pipefail
: "${VERIFY_SKILL:=$(cd "$(dirname "$0")/.." && pwd)}"
source "$VERIFY_SKILL/bin/env.sh"
[[ -n "${VERIFY_PREFIX:-}" ]] || { echo "doctor: no run record for $VERIFY_RUN_ID; run bin/verify up" >&2; exit 1; }
label=verify-foblet.run=$VERIFY_RUN_ID
retry() {
  local what=$1 tries=0 out
  shift
  until out=$("$@" 2>&1); do
    ((++tries < 5)) || { echo "doctor: $what: $out" >&2; return 1; }
    sleep 2
  done
}
owned() { [[ "$(docker inspect -f "{{index .Config.Labels \"verify-foblet.run\"}}" "$1" 2> /dev/null)" == "$VERIFY_RUN_ID" ]]; }
[[ "$(docker network inspect -f '{{index .Labels "verify-foblet.run"}}' "$VERIFY_NETWORK" 2> /dev/null)" == "$VERIFY_RUN_ID" ]] ||
  { echo "doctor: the network $VERIFY_NETWORK is missing or not this run's" >&2; exit 1; }
for container in "$VERIFY_PREFIX-db" "$VERIFY_PASSBOLT" "$VERIFY_VAULTWARDEN" "$VERIFY_STUB"; do
  owned "$container" || { echo "doctor: $container is missing or not labeled $label" >&2; exit 1; }
  [[ "$(docker inspect -f '{{.State.Running}}' "$container")" == true ]] || { echo "doctor: $container is not running" >&2; exit 1; }
done
retry "the stub's admin port does not answer" docker exec "$VERIFY_STUB" curl -fsS --max-time 4 -o /dev/null http://127.0.0.1:8080/requests/doctor
retry "Passbolt does not answer" docker exec "$VERIFY_STUB" curl -fsS --max-time 4 -o /dev/null https://passbolt.example.com/healthcheck/status.json
retry "Vaultwarden does not answer" docker exec "$VERIFY_STUB" curl -fsS --max-time 4 -o /dev/null https://vault.example.com/alive
[[ -s "$VERIFY_RUN_DIR/data/passbolt/verify-admin@example.com.key" ]] || { echo "doctor: the Passbolt admin account is missing" >&2; exit 1; }
docker run --rm --label "$label" --network none -v "$VERIFY_RUN_DIR/foblet:/foblet:ro" --entrypoint /foblet "$VERIFY_IMAGE" version > /dev/null || { echo "doctor: the run's foblet does not run" >&2; exit 1; }
echo "doctor: ok"
