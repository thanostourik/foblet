# foblet runs the connected source program at start and every refresh, keeps its entries when it fails, runs too long or can be changed by others, and drops them when it exits with 77.
# touches: internal/source/command/command.go internal/source/source.go
# covers: foblet list, foblet status, api.sock request
# expects: foblet runs the program when the service starts and every minute, and treats what it prints like the items of any other source (README.md:   A program installed by root can give foblet the entries of any password manager, the way git credential helpers give git its logins. foblet runs it when the service starts and every minute, and treats what it prints like the items of any other source: the same lookup, `list` and `status`.; internal/source/command/command.go: Fetch) -> Fetch again, Changed value
# expects: an item with neither a name nor a URI is left out and status counts it (README.md:   `name`, `uris`, `username`, `secret` and `note` may each be left out. A field foblet does not know fails the whole run, so a misspelt field is not quietly an empty secret. An item with neither a name nor a URI is left out, and `foblet status` counts it.; internal/source/command/command.go: Fetch) -> Unreadable item
# expects: exit status 0 gives the entries, 77 drops what was fetched, any other status or no end within 30 seconds keeps the last fetch and status shows the program's last stderr line, and every stderr line goes to the journal (README.md:   Exit status 0: these are the entries. Exit status 77 (`EX_NOPERM`): the password manager refused the account, and foblet drops what it fetched before. Any other exit status, or no end within 30 seconds: foblet keeps what it fetched last, and `foblet status` shows the last line the program wrote on standard error. Every line it writes on standard error goes to foblet's journal (`journalctl -u foblet`).; internal/source/command/command.go: Fetch, internal/source/command/command.go: orStatus) -> Failure keeps items, Too long keeps items, Refusal drops items
# expects: a program that runs too long is stopped with everything it started (internal/source/command/command.go: Fetch) -> Too long keeps items
# expects: output over 16 MB fails the run (README.md:   It prints the entries on standard output, as JSON, at most 16 MB:; internal/source/command/command.go: Fetch) -> Failure keeps items
# expects: standard error beyond 64 KB keeps its last 64 KB, so status still shows the last line, and the run goes on (README.md:   seconds: foblet keeps what it fetched last, and `foblet status` shows the last line the program wrote on standard error. The last 64 KB it writes on standard error go to foblet's journal (`journalctl -u foblet`), one line at a time.; internal/source/command/command.go: Write) -> Failure keeps items
# expects: a program that exits 0 and leaves a child holding its output still gives its entries (internal/source/command/command.go: Fetch) -> Child holding output
# expects: whatever the program leaves running in its process group is stopped when it ends (README.md:   When it ends, foblet stops whatever it left running in its process group, so a helper that should keep running must start a session of its own (`setsid`).; internal/source/command/command.go: Fetch) -> Child holding output
# expects: the program is checked again before each run, and one that others can now change is not run (internal/source/command/command.go: CheckProgram) -> Changeable program is not run
# expects: a program that exits 77 near the time limit while a child holds its output is a refusal, not a timeout (internal/source/command/command.go: Fetch) -> Refusal at the limit
# expects: before the first run has worked, foblet runs the program again after the short retry only during its first minute, then once a refresh (internal/source/source.go: Run) -> Failing from the start slows down

name=verify-entries-command-sync
program=/usr/local/lib/foblet/sources/$name
h=verify-entries-command-sync

cleanup() { stub forget "$h.example.com" || true; }
listing() { box dev foblet list; }
has_item() { listing | grep -q "^command   $1"; }
items() { source-program items "$name" "{\"items\":[$1]}"; }
login() { printf '{"name":"%s","uris":["https://%s.example.com"],"username":"u","secret":"%s"}' "$1" "$h" "$2"; }
b64() { printf '%s' "$1" | base64 -w0; }
sent() { stub requests "$1" | jq -r '.[-1].headers.Authorization[0]'; }
status_has() { box dev foblet status > "$EVIDENCE/$1" 2>&1 || true; grep -q -F -- "$2" "$EVIDENCE/$1"; }

step "Connect" "A source program that gives one login is connected."
box up > /dev/null
source-program install "$name"
items "$(login "$h-login" secret-1)"
box root foblet connect command --program "$program" 2> /dev/null | grep -q 'it has 1 entry for this account'

step "Fetch again" "An item the program starts to print shows in the list with no restart."
items "$(login "$h-login" secret-1),{\"name\":\"$h-added\"}"
wait_for 20 sh -c "box dev foblet list | grep -q -x 'command   $h-added'"

step "Changed value" "When the program prints a new secret for the login, a request for its address is sent with the new secret."
items "$(login "$h-login" secret-2),{\"name\":\"$h-added\"}"
wait_for 20 sh -c "box dev curl -sS -o /dev/null --unix-socket /run/foblet/api.sock -H 'Foblet-Login: basic' -H 'Foblet-Address: https://$h.example.com' http://$h.example.com/; test \"\$(stub requests $h.example.com | jq -r '.[-1].headers.Authorization[0]')\" = 'Basic $(b64 u:secret-2)'"

step "Unreadable item" "An item with neither a name nor a URI is left out and counted in status, and the journal says so."
items "$(login "$h-login" secret-2),{\"name\":\"$h-added\"},{\"username\":\"lost\"}"
wait_for 20 status_has status-unreadable.txt 'could not be read and are left out: 1'
box root journalctl -u foblet -o cat | grep -q -F 'command: item 3 is left out, it has neither a name nor a URI'
has_item "$h-login"

step "Failure keeps items" "A run that exits 1 is shown with its last stderr line and keeps the items; so does output over 16 MB; stderr over 64 KB is cut to its end without failing the run, so a failure after it still shows its last line; every stderr line is in the journal."
source-program stderr "$name" $'verify first line\nverify vault unreachable\n'
source-program exit "$name" 1
wait_for 20 status_has status-failed.txt "PROBLEM: the last fetch failed: the source program $program failed: verify vault unreachable"
grep -q "^command    $program, 2 entries, fetched" "$EVIDENCE/status-failed.txt"
box root journalctl -u foblet -o cat > "$EVIDENCE/journal-failed.txt"
grep -q -x -F 'command: verify first line' "$EVIDENCE/journal-failed.txt"
has_item "$h-login"
source-program exit "$name" 0
source-program stderr "$name" ''
box root sh -c "head -c 17000000 /dev/zero | tr '\\0' ' ' > /usr/local/share/verify-source/$name/items"
wait_for 20 status_has status-big.txt "PROBLEM: the last fetch failed: the source program $program printed more than 16 MB"
has_item "$h-login"
items "$(login "$h-login" secret-2)"
box root sh -c "for i in \$(seq -w 1 100); do printf 'verify-err-%s %0990d\\n' \$i 0; done > /usr/local/share/verify-source/$name/stderr"
wait_for 20 status_has status-long-stderr.txt "$program, 1 entry, fetched"
if grep -q PROBLEM "$EVIDENCE/status-long-stderr.txt"; then echo "a long stderr failed the run"; exit 1; fi
wait_for 10 sh -c "box root journalctl -u foblet -o cat > '$EVIDENCE/journal-long-stderr.txt'; grep -q '^command: verify-err-100 ' '$EVIDENCE/journal-long-stderr.txt'"
if grep -q '^command: verify-err-001 ' "$EVIDENCE/journal-long-stderr.txt"; then echo "stderr before its last 64 KB reached the journal"; exit 1; fi
box root sh -c "printf '\\nverify last words\\n' >> /usr/local/share/verify-source/$name/stderr"
source-program exit "$name" 1
wait_for 20 status_has status-long-stderr-failed.txt "PROBLEM: the last fetch failed: the source program $program failed: verify last words"
source-program exit "$name" 0
source-program stderr "$name" ''

step "Too long keeps items" "A run that goes past the time limit (shortened in the run) is stopped, with the child it started, and status says it did not finish within 30 seconds; the items stay."
source-program hang "$name" 300
wait_for 20 status_has status-slow.txt "PROBLEM: the last fetch failed: the source program $program did not finish within 30 seconds"
has_item "$h-login"
source-program hang "$name" 0
wait_for 20 sh -c 'test "$(box root pgrep -c -u foblet)" -eq 1'

step "Changeable program is not run" "Once others can write to the program, foblet stops running it and says why, and keeps the items; when only root can again, it runs again."
box root chmod 777 "$program"
wait_for 20 status_has status-writable.txt "PROBLEM: the last fetch failed: foblet runs only a source program that only root can change, and users other than root can write to $program"
has_item "$h-login"
box root chmod 755 "$program"
wait_for 20 sh -c "box dev foblet status > '$EVIDENCE/status-fixed.txt'; ! grep -q PROBLEM '$EVIDENCE/status-fixed.txt'"

step "Refusal drops items" "A run that exits 77 drops the items, and status says the program refused, with its last stderr line."
source-program stderr "$name" 'verify account removed'
source-program exit "$name" 77
wait_for 20 status_has status-refused.txt "PROBLEM: the last fetch failed: the source program $program refused: verify account removed"
grep -q "^command    $program, 0 entries" "$EVIDENCE/status-refused.txt"
if listing | grep -q '^command '; then echo "the list still holds the program's items"; exit 1; fi

step "Child holding output" "A program that prints a new item, exits 0 and leaves a child holding its output for 30 s still gives its entries, with no problem in status, and the child is stopped instead of piling up."
items "$(login "$h-login" secret-2),{\"name\":\"$h-lingered\",\"note\":\"n\"}"
source-program exit "$name" 0
source-program stderr "$name" ''
source-program linger "$name" 30
wait_for 20 sh -c "box dev foblet status > '$EVIDENCE/status-linger.txt'; grep -q '^command    $program, 2 entries, fetched' '$EVIDENCE/status-linger.txt' && ! grep -q PROBLEM '$EVIDENCE/status-linger.txt'"
has_item "$h-lingered"
wait_for 10 sh -c 'test "$(box root pgrep -c -u foblet)" -eq 1'
source-program linger "$name" 0

step "Refusal at the limit" "A program that exits 77 just before the time limit (2 s in this build) and leaves a child holding its output is a refusal, so the items go, not a run that did not finish."
source-program exit "$name" 77
source-program stderr "$name" 'verify refused late'
source-program hang "$name" 1.3
source-program linger "$name" 30
wait_for 20 status_has status-refused-late.txt "PROBLEM: the last fetch failed: the source program $program refused: verify refused late"
if listing | grep -q '^command '; then echo "the list still holds the program's items"; exit 1; fi
source-program hang "$name" 0
source-program linger "$name" 0
source-program stderr "$name" ''

step "Failing from the start slows down" "A service restarted while the program exits 1, so with no run that worked, runs it again at the 1 s retry only during its first refresh interval (3 s in this build), then once a refresh: at most 13 runs in 20 s, where retrying all along makes about 20."
source-program exit "$name" 1
since=$(box root date +%s)
box root systemctl restart foblet
until=$(( $(date +%s) + 20 ))
wait_for 30 sh -c "test \$(date +%s) -ge $until"
box root journalctl -u foblet -o cat --since "@$since" | grep -x -F 'command: args: list' > "$EVIDENCE/runs-failing.txt" || true
runs=$(wc -l < "$EVIDENCE/runs-failing.txt")
echo "runs in 20 s: $runs" >> "$EVIDENCE/runs-failing.txt"
test "$runs" -ge 2
test "$runs" -le 13
