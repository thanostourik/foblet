# Connect foblet to a Passbolt account with foblet connect passbolt: a good login is saved in the store, a bad one saves nothing.
# touches: internal/cli/connect.go internal/source/source.go internal/source/passbolt/passbolt.go internal/store/store.go
# covers: foblet connect passbolt
# expects: connect passbolt connects foblet to one Passbolt account (internal/cli/connect.go: connectPassbolt) -> Connect account A
# expects: connect logs in once to check the server, key and passphrase, saves nothing when the login fails, and on a terminal asks for what was not given (internal/cli/connect.go: connectPassbolt, internal/cli/connect.go: connectSource, internal/source/source.go: Open) -> Wrong passphrase saves nothing, Unreachable address saves nothing, Ask on a terminal
# expects: connect saves the key and passphrase in the store so the service can log in after a reboot, and running it again connects to another account (internal/cli/connect.go: connectSource, internal/store/store.go: SetSource, internal/source/source.go: Open, internal/source/passbolt/passbolt.go: Open, internal/store/store.go: Source) -> Connect account A, Restart service, Connect account B, Failed login keeps account B
# expects: connect saves the address without its trailing slash, the key as the file holds it, and the passphrase without its trailing line breaks (internal/cli/connect.go: connectPassbolt) -> Connect account A
# expects: with Passbolt connected and no terminal, connect passbolt without --replace names the connected account's server and saves nothing (internal/cli/connect.go: connectPassbolt) -> Failed login keeps account B
# expects: on a terminal, connect passbolt asks before replacing the connected account, and the answer yes in any case replaces it (internal/cli/connect.go: confirmReplace) -> Ask on a terminal
# expects: connect reloads the service so it uses the new connection at once (internal/cli/connect.go: connectSource, internal/cli/apply.go: reloadService) -> Connect account A, Connect account B
# expects: connect prints how many items the account has, as 1 entry or N entries (internal/cli/connect.go: connectSource, internal/cli/status.go: entries, internal/source/source.go: Status) -> Connect account A, Connect account B
# expects: connect with anything but exactly passbolt prints its usage (internal/cli/connect.go: connect, internal/cli/connect.go: connectKinds, internal/cli/connect.go: connectPassbolt) -> Refuse usage and non-root
# expects: connect refuses a user who is not root (internal/cli/connect.go: connectPassbolt) -> Refuse usage and non-root
# expects: connect refuses a key file and a passphrase file that are both "-" (internal/cli/connect.go: connectPassbolt) -> Refuse without terminal
# expects: connect with no terminal and no --url says to give all three flags (internal/cli/connect.go: connectPassbolt) -> Refuse without terminal
# expects: connect with no terminal and no --key-file says to give it (internal/cli/connect.go: connectPassbolt) -> Refuse without terminal
# expects: connect with no terminal and no --passphrase-file says to give it (internal/cli/connect.go: connectPassbolt) -> Refuse without terminal
# expects: connect with a key file that cannot be read fails with the reason (internal/cli/connect.go: connectPassbolt) -> Refuse without terminal
# expects: connect refuses an address that is not https, unless it is http on this machine, before it reads the key (internal/cli/connect.go: connectPassbolt) -> Refuse plain http
# expects: a source that was saved with an http address is still used by the service (internal/source/passbolt/passbolt.go: Open) -> Saved http source
# expects: connect reads the key from standard input when the key file is "-" (internal/cli/connect.go: connectPassbolt) -> Connect account B

A=verify-entries-connect-1@example.com
B=verify-entries-connect-2@example.com
accounts=$VERIFY_RUN_DIR/data/passbolt
url=https://passbolt.example.com

cleanup() { passbolt delete-user "$A" || true; passbolt delete-user "$B" || true; }
tty() { box root script -qefc "$1" /dev/null; }
expect_fail() {
  local want=$1
  shift
  if "$@" > "$EVIDENCE/out.txt" 2>&1 < /dev/null; then echo "succeeded, but should fail: $*"; exit 1; fi
  grep -q -F -- "$want" "$EVIDENCE/out.txt" || { echo "wanted '$want', got: $(cat "$EVIDENCE/out.txt")"; exit 1; }
}
no_source() { if box root test -e /var/lib/foblet/source.json; then echo "the store has a source"; exit 1; fi; }

step "Start box" "A fresh box has foblet installed and no Passbolt connection; two accounts exist, the first with one item."
box up > /dev/null
for who in "$A" "$B"; do
  passbolt delete-user "$who" > /dev/null 2>&1 || true
  rm -f "$accounts/$who.key" "$accounts/$who.pass"
  passbolt user "$who" > /dev/null
done
passbolt create "$A" '{"type":"v4","name":"verify-entries-connect-item","uri":"https://verify-entries-connect.example.com","username":"u","password":"p"}' > /dev/null
box put "$accounts/$A.key" /root/a.key
box put "$accounts/$A.pass" /root/a.pass
box put "$accounts/$B.key" /root/b.key
box put "$accounts/$B.pass" /root/b.pass
pass_a=$(cat "$accounts/$A.pass")
{ printf '%s' "$pass_a"; printf '\r\n\r\n'; } > "$EVIDENCE/a-crlf.pass"
box put "$EVIDENCE/a-crlf.pass" /root/a-crlf.pass
box root sh -c 'printf "wrong\n" > /root/wrong.pass'
box dev foblet status > "$EVIDENCE/status-before.txt"
grep -Eq 'source +not connected' "$EVIDENCE/status-before.txt"
no_source

step "Refuse usage and non-root" "connect with no kind, another kind or an extra word prints its usage; connect run by the configured user is refused with a hint to use sudo."
expect_fail 'usage: sudo foblet connect passbolt [--url <address>] [--key-file <file>] [--passphrase-file <file>] [--replace]' box root foblet connect
expect_fail 'usage: sudo foblet connect passbolt' box root foblet connect jira
expect_fail 'usage: sudo foblet connect passbolt' box root foblet connect passbolt extra
expect_fail '"foblet connect" changes the machine: run it with sudo' box dev foblet connect passbolt --url "$url" --key-file /root/a.key --passphrase-file /root/a.pass
no_source

step "Refuse without terminal" "With no terminal, connect names the flag that is missing; both files as - are refused; an unreadable key file fails with its reason."
expect_fail 'no terminal to ask on: give --url, --key-file and --passphrase-file' box root foblet connect passbolt
expect_fail 'no terminal to ask on: give --key-file' box root foblet connect passbolt --url "$url"
expect_fail 'no terminal to ask on: give --passphrase-file' box root foblet connect passbolt --url "$url" --key-file /root/a.key
expect_fail 'only one file can be "-": standard input can be read once' box root foblet connect passbolt --url "$url" --key-file - --passphrase-file -
expect_fail 'open /root/missing.key: no such file or directory' box root foblet connect passbolt --url "$url" --key-file /root/missing.key --passphrase-file /root/a.pass
no_source

step "Refuse plain http" "connect to an http address on another machine, or to one with no scheme, is refused before the key is read; http on this machine is tried."
for plain in http://passbolt.example.com passbolt.example.com; do
  expect_fail "foblet logs in to $plain, so it must be an https:// address (or http:// on this machine)" box root foblet connect passbolt --url "$plain" --key-file /root/missing.key --passphrase-file /root/a.pass
done
expect_fail 'nothing was saved: Passbolt login at http://127.0.0.1:9 failed' box root foblet connect passbolt --url http://127.0.0.1:9 --key-file /root/a.key --passphrase-file /root/a.pass
no_source

step "Wrong passphrase saves nothing" "connect with the right key and a wrong passphrase fails with nothing was saved, and the store has no source."
expect_fail 'nothing was saved: the saved Passbolt key or passphrase is not usable' box root foblet connect passbolt --url "$url" --key-file /root/a.key --passphrase-file /root/wrong.pass
no_source
box dev foblet status | grep -Eq 'source +not connected'

step "Unreachable address saves nothing" "connect to an address that is not Passbolt fails with nothing was saved, and the store has no source."
expect_fail 'nothing was saved: Passbolt login at https://verify-entries-connect.example.com failed' box root foblet connect passbolt --url https://verify-entries-connect.example.com --key-file /root/a.key --passphrase-file /root/a.pass
no_source

step "Connect account A" "connect with an address with a trailing slash and a passphrase file ending in line breaks logs in, prints 1 entry, and saves the source in the store; the service lists the item."
box root foblet connect passbolt --url "$url/" --key-file /root/a.key --passphrase-file /root/a-crlf.pass | tee "$EVIDENCE/connect-a.txt"
grep -q -x "Connected to Passbolt at $url: it has 1 entry for this account." "$EVIDENCE/connect-a.txt"
box root cat /var/lib/foblet/source.json > "$EVIDENCE/source-a.json"
jq -e --rawfile key "$accounts/$A.key" --arg pass "$pass_a" --arg url "$url" '.type == "passbolt" and .url == $url and .key == $key and .passphrase == $pass' "$EVIDENCE/source-a.json" > /dev/null
wait_for 15 sh -c "box dev foblet status | grep -Eq 'passbolt +$url, 1 entry'"
wait_for 15 sh -c "box dev foblet list | grep -q 'passbolt  verify-entries-connect-item'"

step "Restart service" "After the service restarts, it logs in with the saved key and passphrase and has the account's item again."
box root systemctl restart foblet
wait_for 30 sh -c "box dev foblet status | grep -Eq 'passbolt +$url, 1 entry'"
wait_for 15 sh -c "box dev foblet list | grep -q 'passbolt  verify-entries-connect-item'"

step "Saved http source" "The service still logs in to a saved http address: the run's Passbolt answers it with a redirect to https, which the status reports."
box root sh -c 'sed -i s#https://passbolt#http://passbolt# /var/lib/foblet/source.json && systemctl restart foblet'
redirected() { box dev foblet status > "$EVIDENCE/saved-http.txt" || true; grep -q 'Passbolt login at http://passbolt.example.com failed: .*redirect to https://passbolt.example.com' "$EVIDENCE/saved-http.txt"; }
wait_for 30 redirected
box root sh -c 'sed -i s#http://passbolt#https://passbolt# /var/lib/foblet/source.json && systemctl restart foblet'
wait_for 30 sh -c "box dev foblet status | grep -Eq 'passbolt +$url, 1 entry'"

step "Connect account B" "connect again with --replace and the key from standard input connects to the second account: it prints 0 entries, the source is replaced, and the service no longer lists account A's item."
box root foblet connect passbolt --url "$url" --key-file - --passphrase-file /root/b.pass --replace < "$accounts/$B.key" | tee "$EVIDENCE/connect-b.txt"
grep -q -x "Connected to Passbolt at $url: it has 0 entries for this account." "$EVIDENCE/connect-b.txt"
box root cat /var/lib/foblet/source.json > "$EVIDENCE/source-b.json"
jq -e --rawfile key "$accounts/$B.key" --arg pass "$(cat "$accounts/$B.pass")" '.key == $key and .passphrase == $pass' "$EVIDENCE/source-b.json" > /dev/null
wait_for 15 sh -c "box dev foblet status | grep -Eq 'passbolt +$url, 0 entries'"
wait_for 15 sh -c "! box dev foblet list | grep -q 'verify-entries-connect-item'"

step "Failed login keeps account B" "With no terminal, connect without --replace is refused naming the connected Passbolt; a failed login with --replace after a good one leaves the saved source as it was."
expect_fail "foblet is connected to Passbolt at $url, and connecting to Passbolt replaces it: give --replace to do that" box root foblet connect passbolt --url "$url" --key-file /root/a.key --passphrase-file /root/a.pass
box root cat /var/lib/foblet/source.json | cmp - "$EVIDENCE/source-b.json"
expect_fail 'nothing was saved: the saved Passbolt key or passphrase is not usable' box root foblet connect passbolt --url "$url" --key-file /root/a.key --passphrase-file /root/wrong.pass --replace
box root cat /var/lib/foblet/source.json > "$EVIDENCE/source-after.json"
cmp "$EVIDENCE/source-b.json" "$EVIDENCE/source-after.json"

step "Ask on a terminal" "On a terminal, connect with no flags asks to replace account B, then for the address, the key file and the hidden passphrase, then connects to account A."
printf 'YES\n%s\n%s\n%s\n' "$url" /root/a.key "$pass_a" | tty "foblet connect passbolt" > "$EVIDENCE/connect-tty.txt"
grep -q -F "foblet is connected to Passbolt at $url. Connecting to Passbolt replaces it. Replace it? [y/N] " "$EVIDENCE/connect-tty.txt"
grep -q -F 'Passbolt address (https://...): ' "$EVIDENCE/connect-tty.txt"
grep -q -F "File with the account's private key: " "$EVIDENCE/connect-tty.txt"
grep -q -F 'Passphrase of that key: ' "$EVIDENCE/connect-tty.txt"
grep -q -F "Connected to Passbolt at $url: it has 1 entry for this account." "$EVIDENCE/connect-tty.txt"
box root cat /var/lib/foblet/source.json > "$EVIDENCE/source-tty.json"
jq -e --rawfile key "$accounts/$A.key" '.key == $key' "$EVIDENCE/source-tty.json" > /dev/null
