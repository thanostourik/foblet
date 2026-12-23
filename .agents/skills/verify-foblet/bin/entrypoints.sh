#!/usr/bin/env bash
# Every entry point of foblet as <entry point><TAB><file>: CLI commands, the control socket's routes, the SSH agent's
# requests, and the two request forwarders (api.sock and the local addresses).
set -euo pipefail
: "${VERIFY_SKILL:=$(cd "$(dirname "$0")/.." && pwd)}"
cd "$VERIFY_SKILL/../../.."

cli=internal/cli
awk '/commands := map\[string\]func/ { open = 1; next } open && /^\t}/ { open = 0 }
  open && match($0, /"[a-z]+": +[a-zA-Z]+,/) { split(substr($0, RSTART, RLENGTH), part, /[": ,]+/); print part[2], part[3] }' "$cli/cli.go" |
  while read -r name handler; do
    case $name in jira | module | connect) continue ;; esac
    file=$(grep -l "^func $handler(" "$cli"/*.go | head -n 1) || continue
    printf 'foblet %s\t%s\n' "$name" "$file"
  done

file=internal/cli/connect.go
sed -n 's/^\t"\([a-z]*\)": *connect[A-Z][a-z]*,$/foblet connect \1/p' "$file" | sed "s|\$|\t$file|"

file=internal/cli/module.go
sed -n 's/.*case args\[0\] == "\([a-z]*\)".*/foblet module \1/p' "$file" | sed "s|\$|\t$file|"

file=internal/cli/jira.go
awk -v file="$file" '/return dispatch\(top\.Args\(\)/ { open = 1; prefix = "foblet jira" } open && match($0, /"[a-z]+": +[a-z]+\.[a-z]+/) { split(substr($0, RSTART, RLENGTH), part, /"/); name = part[2]; if (name != "attachment") printf "%s %s\t%s\n", prefix, name, file } open && /^\t}\)/ { open = 0 }' "$file"
grep -o 'dispatch(args, map\[string\]func(\[\]string) error{[^}]*}' "$file" | grep -o '"[a-z]*"' | tr -d '"' | sed "s|^|foblet jira attachment |; s|\$|\t$file|"

file=internal/service/service.go
sed -n 's/.*mux\.HandleFunc("\([A-Z]*\) \([^"]*\)".*/control \1 \2/p' "$file" | sed "s|\$|\t$file|"

file=internal/signer/signer.go
sed -n 's/^func ([a-z]* [*a-zA-Z]*) \(List\|SignWithFlags\|Add\|Remove\|RemoveAll\|Lock\|Unlock\|Extension\)(.*/ssh-agent \1/p' "$file" | sed "s|\$|\t$file|"

file=internal/api/api.go
grep -q '^func (s \*Server) ServeHTTP' "$file" && printf 'api.sock request\t%s\n' "$file"

file=internal/address/address.go
grep -q 'Handler: http.HandlerFunc' "$file" && printf 'local address request\t%s\n' "$file"
