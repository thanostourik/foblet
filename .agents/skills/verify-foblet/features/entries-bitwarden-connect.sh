# Connect foblet to a Bitwarden or Vaultwarden account with foblet connect bitwarden: a good API key and master password are saved in the store, a bad one saves nothing.
# touches: internal/cli/connect.go internal/source/bitwarden/bitwarden.go internal/source/bitwarden/crypto.go internal/source/source.go internal/cli/status.go
# covers: foblet connect bitwarden
# expects: connect bitwarden connects foblet to one Bitwarden account, in Bitwarden's cloud or on a server of your own such as Vaultwarden, and replaces the connected source, Passbolt too, once confirmed (README.md: ## `sudo foblet connect bitwarden [--url <address>] [--client-id <id>] [--client-secret-file <file>] [--password-file <file>] [--replace]`; README.md:   Connects foblet to one Bitwarden account, in Bitwarden's cloud or on a server of your own, such as Vaultwarden. It replaces the connected source, Passbolt too, once you confirm it or give `--replace` (see `connect passbolt`).; internal/cli/connect.go: connectBitwarden) -> Connect account A, Replace Passbolt
# expects: with a source connected and no terminal, connect bitwarden without --replace names that source, saves nothing and keeps it (README.md:   One source is connected at a time, so connecting replaces the source that is connected, of any kind. Before it asks for anything else, `connect` names that source and asks whether to replace it: anything but `y` or `yes` saves nothing. `--replace` replaces it without asking, and with no terminal `connect` refuses to replace a source without `--replace`. The same holds for `connect bitwarden` and `connect command`.; internal/cli/connect.go: confirmReplace, internal/cli/connect.go: connectedSource) -> Keep Passbolt
# expects: on a terminal, connect bitwarden asks before replacing the connected source, and an answer other than y or yes saves nothing (internal/cli/connect.go: confirmReplace) -> Keep Passbolt
# expects: on a terminal, the answer y replaces the connected source (internal/cli/connect.go: confirmReplace) -> Ask on a terminal
# expects: --replace replaces the connected source without asking (internal/cli/connect.go: confirmReplace, internal/cli/connect.go: connectBitwarden) -> Connect account B, Replace Passbolt
# expects: foblet logs in with the API key and decrypts the items with the master password, logs in once to check them, saves nothing when that fails, and on a terminal asks for what was not given (README.md:   foblet logs in once and decrypts the account's items to check them. If that fails, nothing is saved. If the service then cannot fetch with it, `connect` says so and exits with an error, and the account stays saved. On a terminal it asks for what you did not give.; internal/cli/connect.go: connectSource, internal/source/bitwarden/bitwarden.go: Fetch, internal/source/bitwarden/bitwarden.go: logIn) -> Wrong master password saves nothing, Wrong client secret saves nothing, Not a Bitwarden server saves nothing, Ask on a terminal
# expects: a master password that does not decrypt the account key is named as such (internal/source/bitwarden/bitwarden.go: read, internal/source/bitwarden/crypto.go: decryptCBC) -> Wrong master password saves nothing
# expects: a client secret the server refuses is a failed login with the server's message (internal/source/bitwarden/bitwarden.go: logIn, internal/source/bitwarden/bitwarden.go: errorMessage) -> Wrong client secret saves nothing
# expects: an address that answers but is not a Bitwarden server is a failed login (internal/source/bitwarden/bitwarden.go: logIn) -> Not a Bitwarden server saves nothing
# expects: an address that cannot be reached is a failed login (internal/source/bitwarden/bitwarden.go: send) -> Not a Bitwarden server saves nothing
# expects: connect bitwarden refuses an address that is not https, except http on this machine, since the API key would travel in clear, before it asks for the credentials (internal/cli/connect.go: connectBitwarden, internal/source/bitwarden/bitwarden.go: Encrypted) -> Not a Bitwarden server saves nothing
# expects: connecting again keeps the device id already saved, so the machine stays one device (internal/cli/connect.go: bitwardenDevice) -> Connect account B
# expects: the kind may come after the flags, as connect passbolt allowed before (internal/cli/connect.go: connect) -> Connect account B
# expects: the API key and master password are saved in the store so the service can log in after a reboot, and each machine is one device named foblet (README.md:   The API key and master password are saved in the store, so the service can log in after a reboot. Each machine shows as a device named `foblet` in the account's devices.; internal/source/bitwarden/bitwarden.go: Open, internal/cli/connect.go: newDeviceID) -> Connect account A, Restart service
# expects: connect saves the address without its trailing slash, the client id without spaces, and the client secret and master password without their trailing line breaks (internal/cli/connect.go: connectBitwarden, internal/cli/connect.go: secret) -> Connect account A
# expects: an address other than Bitwarden's clouds is a server of your own, reached under /identity and /api (internal/source/bitwarden/bitwarden.go: endpoints) -> Connect account A
# expects: a master password made with Argon2id unlocks the account as well as one made with PBKDF2 (internal/source/bitwarden/crypto.go: masterKey) -> Connect account B
# expects: connect prints how many entries the account has (internal/cli/connect.go: connectSource) -> Connect account A, Connect account B
# expects: status shows the connected Bitwarden under its kind, with its address and entries (internal/cli/status.go: status) -> Connect account A
# expects: status says no source is connected before connect (internal/cli/status.go: status) -> Start box
# expects: connect with no kind or an unknown kind prints the usage of every kind, and connect bitwarden with an extra word prints its own (internal/cli/connect.go: connect, internal/cli/connect.go: connectBitwarden) -> Refuse usage and non-root
# expects: connect bitwarden refuses a user who is not root (internal/cli/connect.go: connectBitwarden) -> Refuse usage and non-root
# expects: connect bitwarden refuses a client secret file and a password file that are both "-" (internal/cli/connect.go: connectBitwarden) -> Refuse without terminal
# expects: with no terminal, connect bitwarden names the flag that is missing (internal/cli/connect.go: connectBitwarden, internal/cli/connect.go: secret) -> Refuse without terminal
# expects: a secret file that cannot be read fails with the reason (internal/cli/connect.go: secret) -> Refuse without terminal
# expects: connect reads the client secret from standard input when its file is "-" (internal/cli/connect.go: secret) -> Connect account B

t=$(date +%s)
A=verify-entries-bitwarden-connect-1-$t@example.com
B=verify-entries-bitwarden-connect-2-$t@example.com
P=verify-entries-bitwarden-connect-3-$t@example.com
h=verify-entries-bitwarden-connect
accounts=$VERIFY_RUN_DIR/data/vaultwarden
url=https://vault.example.com

cleanup() {
  vaultwarden delete-user "$A" > /dev/null 2>&1 || true
  vaultwarden delete-user "$B" > /dev/null 2>&1 || true
  passbolt delete-user "$P" > /dev/null 2>&1 || true
}
tty() { box root script -qefc "$1" /dev/null; }
expect_fail() {
  local want=$1
  shift
  if "$@" > "$EVIDENCE/out.txt" 2>&1 < /dev/null; then echo "succeeded, but should fail: $*"; exit 1; fi
  grep -q -F -- "$want" "$EVIDENCE/out.txt" || { echo "wanted '$want', got: $(cat "$EVIDENCE/out.txt")"; exit 1; }
}
no_source() { if box root test -e /var/lib/foblet/source.json; then echo "the store has a source"; exit 1; fi; }
id_a() { cat "$accounts/$A.client_id"; }

step "Start box" "A fresh box has no source connected; account A (PBKDF2) has one login, account B (Argon2id) none."
box up > /dev/null
vaultwarden user "$A" > /dev/null
vaultwarden user "$B" argon2 > /dev/null
vaultwarden create "$A" "{\"type\":\"login\",\"name\":\"$h-item\",\"username\":\"u\",\"password\":\"p\",\"uris\":[\"https://$h.example.com\"]}" > /dev/null
box put "$accounts/$A.client_secret" /root/a.secret
box put "$accounts/$A.password" /root/a.password
box put "$accounts/$B.password" /root/b.password
{ cat "$accounts/$A.password" | tr -d '\n'; printf '\r\n\r\n'; } > "$EVIDENCE/a-crlf.password"
box put "$EVIDENCE/a-crlf.password" /root/a-crlf.password
box root sh -c 'printf "wrong\n" > /root/wrong.txt'
box dev foblet status > "$EVIDENCE/status-before.txt"
grep -q -x 'source     not connected' "$EVIDENCE/status-before.txt"
no_source

step "Refuse usage and non-root" "connect with no kind or an unknown kind prints the usage of both kinds; connect bitwarden with an extra word prints its own; connect bitwarden as the configured user is refused."
expect_fail 'usage: sudo foblet connect passbolt [--url <address>] [--key-file <file>] [--passphrase-file <file>] [--replace]' box root foblet connect
grep -q -F '       sudo foblet connect bitwarden [--url <address>] [--client-id <id>] [--client-secret-file <file>] [--password-file <file>] [--replace]' "$EVIDENCE/out.txt"
expect_fail 'sudo foblet connect bitwarden [--url <address>]' box root foblet connect vaultwarden
expect_fail 'usage: sudo foblet connect bitwarden [--url <address>] [--client-id <id>] [--client-secret-file <file>] [--password-file <file>] [--replace]' box root foblet connect bitwarden extra
if grep -q passbolt "$EVIDENCE/out.txt"; then echo "connect bitwarden printed the Passbolt usage"; exit 1; fi
expect_fail '"foblet connect" changes the machine: run it with sudo' box dev foblet connect bitwarden --url "$url" --client-id "$(id_a)" --client-secret-file /root/a.secret --password-file /root/a.password
no_source

step "Refuse without terminal" "With no terminal, connect bitwarden names the missing flag; both files as - are refused; an unreadable file fails with its reason."
expect_fail 'no terminal to ask on: give --url, --client-id, --client-secret-file and --password-file' box root foblet connect bitwarden
expect_fail 'no terminal to ask on: give --client-id' box root foblet connect bitwarden --url "$url"
expect_fail 'no terminal to ask on: give --client-secret-file' box root foblet connect bitwarden --url "$url" --client-id "$(id_a)"
expect_fail 'no terminal to ask on: give --password-file' box root foblet connect bitwarden --url "$url" --client-id "$(id_a)" --client-secret-file /root/a.secret
expect_fail 'only one file can be "-": standard input can be read once' box root foblet connect bitwarden --url "$url" --client-id "$(id_a)" --client-secret-file - --password-file -
expect_fail 'open /root/missing.txt: no such file or directory' box root foblet connect bitwarden --url "$url" --client-id "$(id_a)" --client-secret-file /root/missing.txt --password-file /root/a.password
no_source

step "Wrong master password saves nothing" "A right API key with a wrong master password logs in but cannot decrypt: connect says the master password does not unlock the account and saves nothing."
expect_fail "nothing was saved: the master password does not unlock the Bitwarden account at $url" box root foblet connect bitwarden --url "$url" --client-id "$(id_a)" --client-secret-file /root/a.secret --password-file /root/wrong.txt
no_source

step "Wrong client secret saves nothing" "A client secret the server refuses is a failed login with Vaultwarden's message, and nothing is saved."
expect_fail "nothing was saved: Bitwarden login at $url failed: the server answered 400: Incorrect client_secret" box root foblet connect bitwarden --url "$url" --client-id "$(id_a)" --client-secret-file /root/wrong.txt --password-file /root/a.password
no_source

step "Not a Bitwarden server saves nothing" "An address that answers but is not Bitwarden, and one that cannot be reached, are failed logins; an http address that is not this machine is refused before the credentials are asked for; nothing is saved."
expect_fail "foblet sends the API key to http://vault.example.com, so it must be an https:// address (or http:// on this machine)" box root foblet connect bitwarden --url http://vault.example.com
expect_fail "nothing was saved: Bitwarden login at https://$h.example.com failed: the answer has no access token" box root foblet connect bitwarden --url "https://$h.example.com" --client-id "$(id_a)" --client-secret-file /root/a.secret --password-file /root/a.password
expect_fail "nothing was saved: Bitwarden login at https://$h.invalid failed:" box root foblet connect bitwarden --url "https://$h.invalid" --client-id "$(id_a)" --client-secret-file /root/a.secret --password-file /root/a.password
no_source

step "Connect account A" "connect with the address as copied from the browser (a trailing slash and #/login), a client id with spaces and a password file ending in line breaks prints 1 entry, saves the trimmed values and a device id, and status and list show the Bitwarden item."
box root foblet connect bitwarden --url "$url/#/login" --client-id " $(id_a) " --client-secret-file /root/a.secret --password-file /root/a-crlf.password | tee "$EVIDENCE/connect-a.txt"
grep -q -x "Connected to Bitwarden at $url: it has 1 entry for this account." "$EVIDENCE/connect-a.txt"
box root cat /var/lib/foblet/source.json > "$EVIDENCE/source-a.json"
jq -e --arg url "$url" --arg id "$(id_a)" --arg secret "$(cat "$accounts/$A.client_secret")" --arg password "$(cat "$accounts/$A.password")" \
  '.type == "bitwarden" and .url == $url and .client_id == $id and .client_secret == $secret and .password == $password and (.device | test("^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$"))' "$EVIDENCE/source-a.json" > /dev/null
wait_for 15 sh -c "box dev foblet status > '$EVIDENCE/status-a.txt'; grep -Eq '^bitwarden  $url, 1 entry, fetched' '$EVIDENCE/status-a.txt'"
wait_for 15 sh -c "box dev foblet list | grep -q -x 'bitwarden $h-item  https://$h.example.com'"

step "Restart service" "After the service restarts, it logs in with the saved API key and master password and has the item again."
box root systemctl restart foblet
wait_for 30 sh -c "box dev foblet status | grep -Eq '^bitwarden  $url, 1 entry'"
wait_for 15 sh -c "box dev foblet list | grep -q 'bitwarden $h-item'"

step "Connect account B" "connect with the kind after a flag, --replace and the client secret on standard input connects to the Argon2id account: it prints 0 entries, keeps the device id, and the service no longer lists account A's item."
box root foblet connect --url "$url" bitwarden --client-id "$(cat "$accounts/$B.client_id")" --client-secret-file - --password-file /root/b.password --replace < "$accounts/$B.client_secret" | tee "$EVIDENCE/connect-b.txt"
grep -q -x "Connected to Bitwarden at $url: it has 0 entries for this account." "$EVIDENCE/connect-b.txt"
box root cat /var/lib/foblet/source.json | jq -e --arg id "$(cat "$accounts/$B.client_id")" --arg device "$(jq -r .device "$EVIDENCE/source-a.json")" '.client_id == $id and .device == $device' > /dev/null
wait_for 15 sh -c "box dev foblet status | grep -Eq '^bitwarden  $url, 0 entries'"
wait_for 15 sh -c "! box dev foblet list | grep -q '$h-item'"

step "Ask on a terminal" "On a terminal, connect bitwarden with no flags asks to replace the connected account B, then for the address, the client id, and the hidden client secret and master password, then connects to account A."
printf 'y\n%s\n%s\n%s\n%s\n' "$url" "$(id_a)" "$(cat "$accounts/$A.client_secret")" "$(cat "$accounts/$A.password")" | tty "foblet connect bitwarden" > "$EVIDENCE/connect-tty.txt"
grep -q -F "foblet is connected to Bitwarden at $url. Connecting to Bitwarden replaces it. Replace it? [y/N] " "$EVIDENCE/connect-tty.txt"
grep -q -F 'Bitwarden address (https://vault.bitwarden.com, https://vault.bitwarden.eu or your own server): ' "$EVIDENCE/connect-tty.txt"
grep -q -F "client_id of the account's API key: " "$EVIDENCE/connect-tty.txt"
grep -q -F "client_secret of the account's API key: " "$EVIDENCE/connect-tty.txt"
grep -q -F 'Master password: ' "$EVIDENCE/connect-tty.txt"
grep -q -F "Connected to Bitwarden at $url: it has 1 entry for this account." "$EVIDENCE/connect-tty.txt"

step "Keep Passbolt" "With Passbolt connected, connect bitwarden with no terminal and no --replace is refused naming Passbolt, and on a terminal the answer n keeps Passbolt; the saved source and the Passbolt item stay."
passbolt user "$P" > /dev/null
passbolt create "$P" "{\"type\":\"v4\",\"name\":\"$h-passbolt\",\"uri\":\"https://$h-p.example.com\",\"username\":\"u\",\"password\":\"p\"}" > /dev/null
pb-connect "$P" --replace | grep -q 'Connected to Passbolt'
wait_for 15 sh -c "box dev foblet list | grep -q 'passbolt  $h-passbolt'"
box root cat /var/lib/foblet/source.json > "$EVIDENCE/source-passbolt.json"
expect_fail "foblet is connected to Passbolt at https://passbolt.example.com, and connecting to Bitwarden replaces it: give --replace to do that" bw-connect "$A"
cp "$EVIDENCE/out.txt" "$EVIDENCE/refuse-replace.txt"
printf 'n\n' | tty "foblet connect bitwarden --url $url --client-id $(id_a) --client-secret-file /root/a.secret --password-file /root/a.password" > "$EVIDENCE/decline-replace.txt" 2>&1 || true
grep -q -F "foblet is connected to Passbolt at https://passbolt.example.com. Connecting to Bitwarden replaces it. Replace it? [y/N] " "$EVIDENCE/decline-replace.txt"
grep -q -F "nothing was saved: foblet stays connected to Passbolt at https://passbolt.example.com" "$EVIDENCE/decline-replace.txt"
if grep -q 'Connected to Bitwarden' "$EVIDENCE/decline-replace.txt"; then echo "connect replaced Passbolt after the answer n"; exit 1; fi
box root cat /var/lib/foblet/source.json | cmp - "$EVIDENCE/source-passbolt.json"
box dev foblet status | grep -Eq '^passbolt +https://passbolt.example.com, 1 entry'
box dev foblet list | grep -q "passbolt  $h-passbolt"

step "Replace Passbolt" "With Passbolt connected, connect bitwarden --replace replaces it: status shows Bitwarden and list has no Passbolt item."
bw-connect "$A" --replace | tee "$EVIDENCE/connect-replace.txt"
grep -q -x "Connected to Bitwarden at $url: it has 1 entry for this account." "$EVIDENCE/connect-replace.txt"
wait_for 15 sh -c "box dev foblet status | grep -Eq '^bitwarden  $url, 1 entry'"
box dev foblet list > "$EVIDENCE/list-replace.txt"
if grep -q '^passbolt' "$EVIDENCE/list-replace.txt"; then echo "Passbolt items are still listed"; exit 1; fi
grep -q "bitwarden $h-item" "$EVIDENCE/list-replace.txt"
