# env.sh: the run's values for recipes and helpers (sourced): VERIFY_NETWORK, VERIFY_PREFIX, VERIFY_IMAGE, VERIFY_STUB,
# VERIFY_STUB_IP, VERIFY_PASSBOLT, VERIFY_VAULTWARDEN, VERIFY_RUN_DIR (its data/ is the stub container's /data).
: "${VERIFY_SKILL:=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
: "${VERIFY_RUN_ID:=$(cat "$VERIFY_SKILL/.cache/run-id" 2> /dev/null)}"
if [[ -f "$VERIFY_SKILL/.cache/run/$VERIFY_RUN_ID/env" ]]; then
  set -a
  source "$VERIFY_SKILL/.cache/run/$VERIFY_RUN_ID/env"
  set +a
fi
