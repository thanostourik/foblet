# Connect foblet to a password manager it does not include with foblet connect command: a program only root can change is run as the foblet user and its entries are used; any other program, or a failing one, saves nothing.
# touches: internal/cli/connect.go internal/source/command/command.go internal/source/source.go
# covers: foblet connect command, foblet list, foblet status
# expects: connect command connects foblet to a password manager it does not include, through a program that prints the entries (README.md: ## `sudo foblet connect command [--program <path>] [--secret-file <file>] [--replace]`; README.md:   Connects foblet to a password manager it does not include, through a program that prints the entries. The program's calling convention is below, under [A password manager foblet does not include](#a-password-manager-foblet-does-not-include).; internal/cli/connect.go: connectCommand) -> Connect
# expects: only a program that root alone can change is accepted: root owns it and every folder above it, and nobody else may write to them (README.md:   `--program`: the program's full path, without `..`. Only a program that root alone can change is accepted: root must own it and every folder above it, and nobody else may write to them. foblet checks this again before each run.; internal/source/command/command.go: CheckProgram, internal/source/command/command.go: onlyRootChanges) -> Refuse programs others can change
# expects: the program must be given by its full path, without .., and be an executable file (internal/source/command/command.go: CheckProgram) -> Refuse programs others can change
# expects: a link to a program is followed, every link and folder on the way is checked, and the file checked is the one run (README.md:   `--program`: the program's full path, without `..`. Only a program that root alone can change is accepted: root must own it, every folder above it and every symbolic link on the way to it, and nobody else may write to them. foblet checks this again before each run, and runs the file it checked.; internal/source/command/command.go: CheckProgram) -> Refuse programs others can change, Connect through a link
# expects: the optional secret is saved in the store and given to the program on standard input at each run (README.md:   `--secret-file`: an optional secret, such as the password manager's token, saved in the store and given to the program on standard input at each run.; internal/source/command/command.go: Fetch) -> Connect, Calling convention
# expects: foblet runs the program once to check it, and saves nothing when it fails (README.md:   foblet runs the program once to check it. If it fails, nothing is saved.; internal/cli/connect.go: connectSource) -> Failing program saves nothing, Connect
# expects: after saving, connect fails when the service's own fetch with the new source fails, such as a program that needs to write outside the service's sandbox (README.md:   foblet runs the program once to check it. If it fails, nothing is saved. Then the service fetches with it, inside its sandbox: if that fails, `connect` says so and exits with an error, and the source stays saved.; internal/cli/connect.go: connectSource) -> Service cannot use it
# expects: a connect interrupted with Ctrl-C, or whose terminal hangs up, stops the program it started and saves nothing, also when the signal comes after the program exited (internal/cli/connect.go: connectSource) -> Failing program saves nothing
# expects: foblet runs the program with the argument list, as the foblet user with its groups, in /, with only PATH in its environment, also when connect runs it as root (README.md:   foblet runs `<program> list` as the foblet user, in `/`, with only `PATH` in its environment and the saved secret on standard input. It runs inside the service's sandbox: the files are read-only except a private `/tmp`, and `/home` is hidden. It must finish within 30 seconds.; internal/source/command/command.go: Fetch, internal/source/command/command.go: serviceUser) -> Calling convention
# expects: a field foblet does not know fails the whole run (README.md:   `name`, `uris`, `username`, `secret` and `note` may each be left out. A field foblet does not know fails the whole run, so a misspelt field is not quietly an empty secret. An item with neither a name nor a URI is left out, and `foblet status` counts it.; internal/source/command/command.go: Fetch) -> Failing program saves nothing
# expects: output that is not the items as JSON, has no items list, or goes on after it fails the run (README.md:   `items` must be there, even when it is empty, and nothing may follow the JSON. `name`, `uris`, `username`, `secret` and `note` may each be left out. A field foblet does not know fails the whole run, so a misspelt field is not quietly an empty secret.; internal/source/command/command.go: Fetch) -> Failing program saves nothing
# expects: a program that exits with another status than 0 fails with the last line it wrote on standard error, or its exit status when it wrote none (internal/source/command/command.go: Fetch, internal/source/command/command.go: orStatus) -> Failing program saves nothing
# expects: connect prints how many entries the program gave, and status and list show them under the kind command (internal/cli/connect.go: connectSource, internal/cli/status.go: status) -> Connect
# expects: the saved program path is cleaned and the secret loses its trailing line breaks (internal/cli/connect.go: connectCommand) -> Connect
# expects: connect command with an extra word prints its usage, and connect with no kind lists it (internal/cli/connect.go: connect, internal/cli/connect.go: connectCommand) -> Refuse usage and non-root
# expects: connect command refuses a user who is not root (internal/cli/connect.go: connectCommand) -> Refuse usage and non-root
# expects: with no terminal and no --program, connect command says to give it, and on a terminal it asks for it (internal/cli/connect.go: connectCommand) -> Refuse usage and non-root, Ask on a terminal
# expects: connect command, too, asks before replacing the connected source, and --replace replaces it without asking (README.md:   One source is connected at a time, so connecting replaces the source that is connected, of any kind. Before it asks for anything else, `connect` names that source and asks whether to replace it: anything but `y` or `yes` saves nothing. `--replace` replaces it without asking, and with no terminal `connect` refuses to replace a source without `--replace`. The same holds for `connect bitwarden` and `connect command`.; internal/cli/connect.go: connectCommand) -> Connect through a link, Ask on a terminal
# expects: the program runs in a session of its own, so it cannot reach the terminal connect runs on (internal/source/command/command.go: Fetch) -> Ask on a terminal

name=verify-entries-command-connect
program=/usr/local/lib/foblet/sources/$name
h=verify-entries-command-connect

expect_fail() {
  local want=$1
  shift
  if "$@" > "$EVIDENCE/out.txt" 2>&1 < /dev/null; then echo "succeeded, but should fail: $*"; exit 1; fi
  grep -q -F -- "$want" "$EVIDENCE/out.txt" || { echo "wanted '$want', got: $(cat "$EVIDENCE/out.txt")"; exit 1; }
}
no_source() { if box root test -e /var/lib/foblet/source.json; then echo "the store has a source"; exit 1; fi; }
connect() { box root foblet connect command --program "$@"; }
sha() { printf '%s' "$1" | sha256sum | cut -c 1-16; }

step "Start box" "A box has the source program, owned by root, giving two items, and copies of it that others can change; no source is connected."
box up > /dev/null
source-program install "$name"
source-program items "$name" "{\"items\":[{\"name\":\"$h-key\",\"note\":\"a note\"},{\"name\":\"$h-login\",\"uris\":[\"https://$h.example.com\"],\"username\":\"u\",\"secret\":\"s\"}]}"
box root sh -c "
  cp $program /tmp/$name && chmod 755 /tmp/$name
  mkdir -p /opt/verify-dev && cp $program /opt/verify-dev/$name && chown dev /opt/verify-dev/$name
  mkdir -p /opt/verify-group && chmod 775 /opt/verify-group && cp $program /opt/verify-group/$name
  cp $program /usr/local/lib/foblet/sources/$name-plain && chmod 644 /usr/local/lib/foblet/sources/$name-plain
  ln -sf /opt/verify-dev/$name /usr/local/lib/foblet/sources/$name-link-out
  mkdir -p /opt/verify-links && ln -sf $program /opt/verify-links/$name && chown -h dev /opt/verify-links/$name
  mkdir -p /opt/verify-hop && chown dev /opt/verify-hop && ln -sf $program /opt/verify-hop/$name
  ln -sf /opt/verify-hop/$name /usr/local/lib/foblet/sources/$name-hop
  ln -sf $program /usr/local/bin/$name
  printf 'verify-command-secret\r\n' > /root/secret.txt
  groupadd -f verify-source && usermod -aG verify-source foblet && systemctl restart foblet
"
box dev foblet status > "$EVIDENCE/status-before.txt"
grep -q -x 'source     not connected' "$EVIDENCE/status-before.txt"

step "Refuse usage and non-root" "connect with no kind lists connect command's usage; connect command with an extra word prints it; the configured user is refused; with no terminal and no --program, connect asks for --program."
expect_fail '       sudo foblet connect command [--program <path>] [--secret-file <file>] [--replace]' box root foblet connect
expect_fail 'usage: sudo foblet connect command [--program <path>] [--secret-file <file>] [--replace]' box root foblet connect command extra
expect_fail '"foblet connect" changes the machine: run it with sudo' box dev foblet connect command --program "$program"
expect_fail 'no terminal to ask on: give --program' box root foblet connect command
no_source

step "Refuse programs others can change" "A relative path, a path with .., a program in a folder anyone can write to, one owned by another user, one in a group-writable folder, a file that cannot run, a link to a program another user owns, a link another user owns and a link through a folder another user owns are all refused, and nothing is saved."
expect_fail "the source program must be given by its full path, not \"usr/local/lib/foblet/sources/$name\"" connect "usr/local/lib/foblet/sources/$name"
expect_fail "give the source program's path without \"..\", not \"/usr/local/lib/foblet/../foblet/sources/$name\"" connect "/usr/local/lib/foblet/../foblet/sources/$name"
expect_fail 'foblet runs only a source program that only root can change, and users other than root can write to /tmp' connect "/tmp/$name"
expect_fail "foblet runs only a source program that only root can change, and /opt/verify-dev/$name belongs to uid 1000" connect "/opt/verify-dev/$name"
expect_fail 'foblet runs only a source program that only root can change, and users other than root can write to /opt/verify-group' connect "/opt/verify-group/$name"
expect_fail "the source program /usr/local/lib/foblet/sources/$name-plain is not an executable file" connect "/usr/local/lib/foblet/sources/$name-plain"
expect_fail "/opt/verify-dev/$name belongs to uid 1000" connect "/usr/local/lib/foblet/sources/$name-link-out"
expect_fail "/opt/verify-links/$name belongs to uid 1000" connect "/opt/verify-links/$name"
expect_fail "foblet runs only a source program that only root can change, and /opt/verify-hop belongs to uid 1000" connect "/usr/local/lib/foblet/sources/$name-hop"
expect_fail "lstat /usr/local/lib/foblet/sources/$name-missing: no such file or directory" connect "/usr/local/lib/foblet/sources/$name-missing"
no_source

step "Failing program saves nothing" "A program that exits 1 fails with its last stderr line, or its exit status when it wrote none; output that is not JSON, has no items list, goes on after the JSON, or has a field foblet does not know, fails too; Ctrl-C or a hang-up stops the program, and Ctrl-C after it exited still saves nothing; nothing is saved."
source-program exit "$name" 1
source-program stderr "$name" $'first line\nverify vault unreachable\n'
expect_fail "nothing was saved: the source program $program failed: verify vault unreachable" connect "$program"
source-program items "$name" 'not json'
source-program exit "$name" 0
source-program stderr "$name" ''
expect_fail "nothing was saved: the source program $program printed something other than its items as JSON" connect "$program"
for empty in '{}' '{"items":null}'; do
  source-program items "$name" "$empty"
  expect_fail "nothing was saved: the source program $program printed no \"items\" list" connect "$program"
done
source-program items "$name" '{"items":[]} {"items":[]}'
expect_fail "nothing was saved: the source program $program printed something after its items" connect "$program"
source-program items "$name" "{\"items\":[{\"name\":\"$h-key\",\"password\":\"oops\"}]}"
expect_fail "nothing was saved: the source program $program printed something other than its items as JSON: json: unknown field \"password\"" connect "$program"
source-program items "$name" '{"items":[]}'
source-program hang "$name" 300
box root timeout -s INT 2 foblet connect command --program "$program" > /dev/null 2>&1 || true
wait_for 5 sh -c "! box root pgrep -u foblet -f 'sources/$name'"
box root timeout -s HUP 1 foblet connect command --program "$program" > /dev/null 2>&1 || true
wait_for 5 sh -c "! box root pgrep -u foblet -f 'sources/$name'"
source-program hang "$name" 0
source-program linger "$name" 30
expect_fail "nothing was saved: interrupted" box root timeout -s INT 0.5 foblet connect command --program "$program"
source-program linger "$name" 0
box root sh -c "printf '#!/bin/sh\nexit 3\n' > $program"
expect_fail "nothing was saved: the source program $program failed: exit status 3" connect "$program"
source-program install "$name"
no_source

step "Connect" "connect with a path to clean and a secret file ending in line breaks prints 2 entries, saves the program and the trimmed secret, and status and list show the items under command."
source-program items "$name" "{\"items\":[{\"name\":\"$h-key\",\"note\":\"a note\"},{\"name\":\"$h-login\",\"uris\":[\"https://$h.example.com\"],\"username\":\"u\",\"secret\":\"s\"}]}"
box root foblet connect command --program "/usr/local/lib/foblet//sources/./$name" --secret-file /root/secret.txt > "$EVIDENCE/connect.txt" 2> "$EVIDENCE/connect-stderr.txt"
grep -q -x "Connected to the source program at $program: it has 2 entries for this account." "$EVIDENCE/connect.txt"
box root cat /var/lib/foblet/source.json | jq -e --arg program "$program" '.type == "command" and .program == $program and .secret == "verify-command-secret"' > /dev/null
wait_for 15 sh -c "box dev foblet status > '$EVIDENCE/status.txt'; grep -Eq '^command    $program, 2 entries, fetched' '$EVIDENCE/status.txt'"
box dev foblet list > "$EVIDENCE/list.txt"
grep -q -x "command   $h-key" "$EVIDENCE/list.txt"
grep -q -x "command   $h-login  https://$h.example.com" "$EVIDENCE/list.txt"

step "Calling convention" "Both the run by connect, as root, and the service's runs call the program with list, as the foblet user with its groups, in /, with only PATH and the saved secret on standard input; its stderr lines go to foblet's journal."
want="user: foblet groups: foblet verify-source cwd: / env: PATH"
grep -q -F "command: args: list" "$EVIDENCE/connect-stderr.txt"
grep -q "command: $want$" "$EVIDENCE/connect-stderr.txt"
grep -q -F "command: secret: $(sha verify-command-secret)" "$EVIDENCE/connect-stderr.txt"
wait_for 15 sh -c "box root journalctl -u foblet -o cat > '$EVIDENCE/journal.txt'; grep -q -F 'command: secret: $(sha verify-command-secret)' '$EVIDENCE/journal.txt'"
grep -q -x -F "command: args: list" "$EVIDENCE/journal.txt"
grep -q -x -F "command: $want" "$EVIDENCE/journal.txt"

step "Connect through a link" "With --replace, a link that root owns, to the program, is accepted, and its path is the one saved."
box root foblet connect command --program "/usr/local/bin/$name" --replace 2> /dev/null | grep -q -x "Connected to the source program at /usr/local/bin/$name: it has 2 entries for this account."
box root cat /var/lib/foblet/source.json | jq -e --arg program "/usr/local/bin/$name" '.program == $program and (has("secret") | not)' > /dev/null

step "Ask on a terminal" "On a terminal, connect command with no flags asks to replace the connected program, then for the program's path, and connects; the program cannot open that terminal."
printf 'yes\n%s\n' "$program" | box root script -qefc "foblet connect command" /dev/null > "$EVIDENCE/connect-tty.txt"
grep -q -F "foblet is connected to the source program at /usr/local/bin/$name. Connecting to the source program replaces it. Replace it? [y/N] " "$EVIDENCE/connect-tty.txt"
grep -q -F 'Full path of the source program: ' "$EVIDENCE/connect-tty.txt"
grep -q -F "Connected to the source program at $program: it has 2 entries for this account." "$EVIDENCE/connect-tty.txt"
grep -q -F "command: tty: no" "$EVIDENCE/connect-tty.txt"

step "Service cannot use it" "A program that works when connect runs it, but cannot write its cache inside the service's sandbox, is saved, and connect fails saying the service cannot use it."
box root sh -c "mkdir -p /var/cache/verify-$name && chown foblet /var/cache/verify-$name && cat > $program-cache && chmod 755 $program-cache" << SCRIPT
#!/bin/sh
cat > /dev/null
touch /var/cache/verify-$name/probe 2> /dev/null || { echo "verify cache is read-only" >&2; exit 1; }
echo '{"items":[]}'
SCRIPT
expect_fail "the service cannot use it, though: the source program $program-cache failed: verify cache is read-only" connect "$program-cache" --replace
grep -q -x -F "Connected to the source program at $program-cache: it has 0 entries for this account." "$EVIDENCE/out.txt"
box root cat /var/lib/foblet/source.json | jq -e --arg program "$program-cache" '.program == $program' > /dev/null
