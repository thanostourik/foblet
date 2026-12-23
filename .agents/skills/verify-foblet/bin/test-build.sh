#!/usr/bin/env bash
# test-build.sh <version> <output>: build foblet from a copy of this checkout's source with the run's shorter timers and
# the run's own release key (PROJECT.md, Timers and Update), as version <version> (dev, or vX.Y.Z for a fake release).
set -euo pipefail
: "${VERIFY_SKILL:=$(cd "$(dirname "$0")/.." && pwd)}"
version=${1:?usage: test-build.sh <version> <output>} out=${2:?usage: test-build.sh <version> <output>}
root=$(cd "$VERIFY_SKILL/../../.." && pwd)
out=$(realpath -m "$out")
cache=$VERIFY_SKILL/.cache
"$VERIFY_SKILL/bin/release-key" > /dev/null
mkdir -p "$cache/build"
src=$(mktemp -d "$cache/build/src.XXXXXX")
trap 'rm -rf "$src"' EXIT
cp -r "$root/go.mod" "$root/go.sum" "$root/main.go" "$root/internal" "$src/"
shorten() {
  local file=$src/$1 name=$2 from=$3 to=$4
  sed -i -E "s/^(\s*$name\s*=\s*)$from$/\1$to/" "$file"
  local line
  line=$(grep -E "^\s*$name\s*=" "$file") || true
  [[ "$line" == *"= $to" ]] || { echo "test-build.sh: $1 has no '$name = $from' any more; update the Timers section of PROJECT.md and this script" >&2; exit 1; }
}
shorten internal/source/source.go refreshEvery 'time\.Minute' '3 * time.Second'
shorten internal/source/source.go retryEvery '5 \* time\.Second' 'time.Second'
shorten internal/source/source.go firstAnswerWait '30 \* time\.Second' '6 * time.Second'
shorten internal/source/command/command.go runFor '30 \* time\.Second' '2 * time.Second'
shorten internal/forward/jira.go failedLoginPause 'time\.Minute' '3 * time.Second'
shorten internal/forward/jira.go wrongLoginPause 'time\.Hour' '6 * time.Second'
shorten internal/forward/jira.go youngSession '10 \* time\.Second' '2 * time.Second'
shorten internal/address/address.go idleTimeout '30 \* time\.Second' '6 * time.Second'
shorten internal/api/api.go followWithin 'time\.Minute' '6 * time.Second'
cp "$cache/release-key/public.pem" "$src/internal/cli/release-key.pem"
mkdir -p "$(dirname "$out")"
(cd "$src" && CGO_ENABLED=0 go build -trimpath -ldflags "-X github.com/thanostourik/foblet/internal/cli.version=$version" -o "$out.tmp.$$" .)
mv "$out.tmp.$$" "$out"
