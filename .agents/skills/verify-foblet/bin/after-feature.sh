#!/usr/bin/env bash
# after-feature.sh: remove the finished feature's boxes, so it holds nothing until bin/verify down.
: "${VERIFY_SKILL:=$(cd "$(dirname "$0")/.." && pwd)}"
source "$VERIFY_SKILL/bin/env.sh"
feature=${VERIFY_SESSION:-${VERIFY_FEATURE:-manual}}
mapfile -t boxes < <(docker ps -aq --filter "label=verify-foblet.run=$VERIFY_RUN_ID" --filter "label=verify-foblet.feature=$feature")
((${#boxes[@]} == 0)) || docker rm -f "${boxes[@]}" > /dev/null
