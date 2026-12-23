#!/usr/bin/env bash
# Every handler behind an entry point of foblet as <name><TAB><file>: the function each CLI command runs, each control
# socket route (named by its route), each SSH agent request the signer answers, and the forwarders' handlers.
set -euo pipefail
: "${VERIFY_SKILL:=$(cd "$(dirname "$0")/.." && pwd)}"
cd "$VERIFY_SKILL/../../.."

cli=internal/cli
awk '/commands := map\[string\]func/ { open = 1; next } open && /^\t}/ { open = 0 }
  open && match($0, /": +[a-zA-Z]+,/) { name = substr($0, RSTART + 3, RLENGTH - 4); sub(/^ +/, "", name); print name }' "$cli/cli.go" |
  while read -r name; do
    file=$(grep -l "^func $name(" "$cli"/*.go | head -n 1) || continue
    printf '%s\t%s\n' "$name" "$file"
  done

sed -n 's/^\t"[a-z]*": *\(connect[A-Z][a-z]*\),$/\1/p' "$cli/connect.go" | sed "s|\$|\t$cli/connect.go|"

sed -n 's/.*return \(addModule\|removeModule\|listModules\)(.*/\1/p' "$cli/module.go" | sed "s|\$|\t$cli/module.go|"

grep -o '"[a-z]*": *[a-z]*\.[a-z]*' "$cli/jira.go" | sed 's/.*\.//' | grep -v -x attachment |
  while read -r name; do if grep -q "^func (j \*jiraRun) $name(" "$cli/jira.go"; then printf '%s\t%s\n' "$name" "$cli/jira.go"; fi; done

file=internal/service/service.go
sed -n 's/.*mux\.HandleFunc("\([A-Z]* [^"]*\)".*/\1/p' "$file" | sed "s|\$|\t$file|"

file=internal/signer/signer.go
sed -n 's/^func ([a-z]* [*a-zA-Z]*) \(List\|SignWithFlags\|Add\|Remove\|RemoveAll\|Lock\|Unlock\|Extension\)(.*/\1/p' "$file" | sed "s|\$|\t$file|"

file=internal/api/api.go
sed -n 's/^func (s \*Server) \(ServeHTTP\|route\)(.*/\1/p' "$file" | sed "s|\$|\t$file|"

file=internal/address/address.go
sed -n 's/^func (a \*Address) \(addLogin\|send\)(.*/\1/p' "$file" | sed "s|\$|\t$file|"

file=internal/forward/jira.go
grep -q '^func (j \*jiraSession) RoundTrip(' "$file" && printf 'RoundTrip\t%s\n' "$file"
