#!/usr/bin/env bash
# lib.sh <recipe>: run one feature recipe for bin/verify. Shipped by create-project-verification-skill; never edit it in the project.
# A recipe gets: step <label>, wait_for <seconds> <command...>, a cleanup function it may define, $EVIDENCE, $VERIFY_FEATURE, $VERIFY_RUN_ID, bin/ on PATH.
set -Eeuo pipefail
[[ -n "${VERIFY_RUNNER:-}" ]] || { echo "lib.sh: drive recipes with bin/verify <feature>, which queues them and counts the drive" >&2; exit 2; }
cd "$VERIFY_ROOT"
export PATH="$VERIFY_SKILL/bin:$PATH"
verify_step=Start verify_step_since=$EPOCHSECONDS

step() {
  [[ -z ${VERIFY_UNTIL:-} || $verify_step != "$VERIFY_UNTIL" ]] || exit 0
  [[ -z ${VERIFY_TIMING:-} ]] || printf 'step %s\n' "${EPOCHREALTIME/,/.}" >> "$VERIFY_TIMING" || true
  verify_step=$1 verify_step_since=$EPOCHSECONDS
  printf '%s\n' "$1" > "$VERIFY_DIR/step"
  printf '%s\n' "${2:-}" > "$VERIFY_DIR/intent"
  printf '\n== %s: %s (at %ss)\n' "$1" "${2:-}" "$SECONDS"
}

# Runs Maestro commands on stdin that are split into steps by `step "<label>" "<what it proves>"` lines.
maestro_batch() {
  local line flow=""
  local header='^step "([^"]+)" "([^"]+)"$'
  while IFS= read -r line; do
    if [[ ! $line =~ $header ]]; then
      flow+=$line$'\n'
      continue
    fi
    [[ -z $flow ]] || maestro.sh flow <<< "$flow"
    flow=""
    step "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
  done
  maestro.sh flow <<< "$flow"
}

known_failure() {
  [[ $1 =~ ^[a-z0-9][a-z0-9-]*$ ]] || exit 2
  printf '%s\n' "$1" > "$VERIFY_DIR/defect"
  echo "known_failure $1" > "$VERIFY_DIR/error"
  echo "Observed defect $1"
  exit 86
}

wait_for() {
  local seconds=$1 out=$VERIFY_DIR/wait.out
  shift
  local until=$((SECONDS + seconds))
  until "$@" > "$out" 2>&1; do
    if ((SECONDS >= until)); then
      echo "wait_for: not met within ${seconds}s: $*"
      tail -n 20 "$out"
      return 1
    fi
    sleep 0.5
  done
  cat "$out"
}

cleanup() { :; }

# grep -q stops reading at its first match, and under pipefail the command writing into it then dies of SIGPIPE.
# This grep drops -q and discards the output instead, so it reads all its input.
grep() {
  local arg args=() quiet= options=1
  for arg in "$@"; do
    if ((options)) && [[ $arg == -- || $arg != -* ]]; then options=0; fi
    if ((options)) && [[ $arg == --quiet || $arg == --silent ]]; then quiet=1; continue; fi
    if ((options)) && [[ $arg == -[!-]* && $arg == *q* ]]; then
      quiet=1 arg=${arg//q/}
      [[ $arg == - ]] && continue
    fi
    args+=("$arg")
  done
  [[ -n $quiet ]] || { command grep "$@" || return; return 0; }
  command grep "${args[@]}" > /dev/null || return
}

verify_end() {
  local status=$? cleanup_status
  trap - EXIT TERM INT ERR
  set +e
  if ((status)); then
    printf 'fail\n' > "$VERIFY_DIR/result"
    [[ -x "$VERIFY_SKILL/bin/observe.sh" ]] && timeout 30 "$VERIFY_SKILL/bin/observe.sh" "$EVIDENCE/failure.txt" > /dev/null 2>&1
    if [[ -x "$VERIFY_SKILL/bin/server-errors.sh" ]]; then
      timeout 30 "$VERIFY_SKILL/bin/server-errors.sh" "$verify_step_since" > "$EVIDENCE/server-errors.txt"
      [[ -s "$EVIDENCE/server-errors.txt" ]] || rm -f "$EVIDENCE/server-errors.txt"
    fi
  else
    printf 'pass\n' > "$VERIFY_DIR/result"
  fi
  [[ -z ${VERIFY_TIMING:-} ]] || printf 'cleanup %s\n' "${EPOCHREALTIME/,/.}" >> "$VERIFY_TIMING"
  printf '\n== Clean up (at %ss)\n' "$SECONDS"
  (set -e; cleanup)
  cleanup_status=$?
  if [[ -x "$VERIFY_SKILL/bin/after-feature.sh" ]]; then
    timeout 60 "$VERIFY_SKILL/bin/after-feature.sh" || cleanup_status=1
  fi
  ((cleanup_status == 0)) || printf 'cleanup-failed\n' >> "$VERIFY_DIR/result"
  exit "$status"
}

trap 'printf "%s (line %s, exit %s)\n" "$BASH_COMMAND" "$LINENO" "$?" > "$VERIFY_DIR/error"' ERR
trap verify_end EXIT
trap 'exit 143' TERM INT
[[ -f "$VERIFY_SKILL/bin/env.sh" ]] && source "$VERIFY_SKILL/bin/env.sh"
source "$1"
