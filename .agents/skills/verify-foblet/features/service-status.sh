# Check what foblet has loaded and what is wrong with foblet status, which exits with 1 when something is wrong.
# touches: internal/cli/status.go internal/service/service.go
# covers: foblet status
# expects: status shows what is loaded, what is missing, and why (README.md: ## `foblet status`) -> Fresh status, Modules and addresses, Problems found
# expects: status exits with 1 when something is wrong, so a script can check it (README.md:   Shows what is loaded, what is missing, and why. It exits with 1 when something is wrong, so a script can check it.) -> Problems found, Store unreadable, Passbolt fetch failed, Passbolt never answered, Service not running
# expects: status prints the configured user, an empty store, no Passbolt, no ssh keys, no modules and no addresses on a fresh install, and exits 0 (status.go: status) -> Fresh status
# expects: status counts the store's entries, "1 entry" for one and "N entries" for more (status.go: status, status.go: entries) -> Count entries
# expects: status shows an ssh key that is loaded with the entry it came from, its type and fingerprint (status.go: status) -> SSH key loaded
# expects: status shows a front login module with its hosts and the entry that holds its login (status.go: status) -> Modules and addresses
# expects: status shows a local address with where it listens, its upstream, how it logs in and the entry that holds its login (status.go: status) -> Modules and addresses
# expects: status marks as PROBLEM an ssh key that cannot be loaded, a module and an address whose login entry is missing, and an address that cannot listen, and ends with how many problems there are (status.go: status) -> Problems found
# expects: status marks a store that cannot be read as a PROBLEM (status.go: status) -> Store unreadable
# expects: status shows a connected Passbolt with its address, its entries and how long ago it was fetched (status.go: status) -> Passbolt connected
# expects: status marks as PROBLEM that the last fetch of a connected Passbolt failed, with its address, its entries and the fetch time (status.go: status) -> Passbolt fetch failed
# expects: status marks as PROBLEM a Passbolt that has never answered (status.go: status) -> Passbolt never answered
# expects: status says when the service is not running and exits 1 (status.go: status) -> Service not running
# expects: status says when a module file has an error, besides the service not running (status.go: status) -> Module file broken
# expects: status says when the config file has an error, besides the service not running (status.go: status) -> Config file broken
# expects: status tells how many Passbolt items could not be read and are left out (status.go: status) -> Unreadable items

email=verify-service-status-1@example.com
key=verify-service-status-key
front=front-service-status.example.com
gitx=https://git-service-status.example.com
gity=https://git-blocked-service-status.example.com

cleanup() { passbolt delete-user "$email" > /dev/null 2>&1 || true; }

st() { rc=0; box dev foblet status > "$EVIDENCE/$1" 2>&1 || rc=$?; }
status_has() { rc=0; box dev foblet status > "$EVIDENCE/wait-status.txt" 2>&1 || rc=$?; grep -q -F -e "$1" "$EVIDENCE/wait-status.txt"; }
cfg() { box root sh -c 'cat > /etc/foblet/foblet.toml'; }

step "Fresh status" "On a fresh install foblet status prints the user, an empty store, no Passbolt, no keys, no modules and no addresses, and exits 0."
box up > /dev/null
st fresh.txt
test "$rc" -eq 0
grep -q -x 'user       dev' "$EVIDENCE/fresh.txt"
grep -q -x 'store      0 entries' "$EVIDENCE/fresh.txt"
grep -q -x 'source     not connected' "$EVIDENCE/fresh.txt"
grep -q -x 'ssh keys   signer at /run/foblet/ssh.sock' "$EVIDENCE/fresh.txt"
grep -q -x 'modules    requests at /run/foblet/api.sock' "$EVIDENCE/fresh.txt"
test "$(grep -c -x '  none configured' "$EVIDENCE/fresh.txt")" -eq 2
grep -q -x '  no custom modules' "$EVIDENCE/fresh.txt"
grep -q -x 'addresses' "$EVIDENCE/fresh.txt"
if grep -q PROBLEM "$EVIDENCE/fresh.txt"; then exit 1; fi

step "Count entries" "One entry in the store shows as \"1 entry\", two as \"2 entries\"."
printf 'verify-service-status-secret-1\n' | box root foblet set "$gitx" --username verify-service-status-user --secret-file - > /dev/null
st one.txt
grep -q -x 'store      1 entry' "$EVIDENCE/one.txt"
box root ssh-keygen -q -t ed25519 -N '' -f /root/verify-key
box root sh -c "foblet set $key --note-file - < /root/verify-key" > /dev/null
st two.txt
grep -q -x 'store      2 entries' "$EVIDENCE/two.txt"

step "SSH key loaded" "With the key's entry in the store and in the config, status shows the key loaded from the store with its type and fingerprint."
fingerprint=$(box root ssh-keygen -lf /root/verify-key.pub | cut -d' ' -f2)
cfg <<EOF
user = "dev"

[ssh]
keys = ["$key"]
EOF
box root foblet apply
st key.txt
test "$rc" -eq 0
grep -q -F "$key loaded from store, ssh-ed25519 $fingerprint" "$EVIDENCE/key.txt"

step "Modules and addresses" "With a module and an address whose login entries exist, status shows the module's hosts and entry, and the address's listening place, upstream, login and entry, all loaded from the store."
printf 'verify-service-status-front-secret\n' | box root foblet set "https://$front/auth-gate" --username verify-service-status-front-user --secret-file - > /dev/null
printf '[front]\nhosts = ["%s"]\nlogin = "https://%s/auth-gate"\ntype = "basic"\n' "$front" "$front" | box put /dev/stdin /root/verify-service-status-front.toml
box root foblet module add /root/verify-service-status-front.toml
cfg <<EOF
user = "dev"

[ssh]
keys = ["$key"]

[address.gitx]
upstream = "$gitx"
port = 7413
login = "basic"
git = true
EOF
box root foblet apply
st both.txt
test "$rc" -eq 0
grep -q -F "verify-service-status-front front login for $front" "$EVIDENCE/both.txt"
grep -q -F "login entry https://$front/auth-gate: loaded from store" "$EVIDENCE/both.txt"
grep -q -F "gitx         http://127.0.0.1:7413 -> $gitx (basic)" "$EVIDENCE/both.txt"
grep -q -F "login entry $gitx: loaded from store" "$EVIDENCE/both.txt"
if grep -q PROBLEM "$EVIDENCE/both.txt"; then exit 1; fi

step "Problems found" "With a missing key entry, a missing module login entry, and an address with no entry on a port that is taken, status marks each as PROBLEM, ends with 4 problem(s), and exits 1."
box root openssl req -x509 -newkey ed25519 -nodes -keyout /root/block.key -out /root/block.crt -subj /CN=verify -days 1 2> /dev/null
box root systemd-run -q --unit=verify-block openssl s_server -accept 127.0.0.1:7415 -key /root/block.key -cert /root/block.crt -www
wait_for 10 box root systemctl is-active verify-block
box root foblet rm "https://$front/auth-gate" > /dev/null
cfg <<EOF
user = "dev"

[ssh]
keys = ["$key", "verify-service-status-nokey"]

[address.gitx]
upstream = "$gitx"
port = 7413
login = "basic"
git = true

[address.gity]
upstream = "$gity"
port = 7415
login = "basic"
git = true
EOF
box root foblet apply > "$EVIDENCE/apply-problems.txt" 2>&1 || true
st problems.txt
test "$rc" -eq 1
grep -q -F 'verify-service-status-nokey PROBLEM: no entry for "verify-service-status-nokey"' "$EVIDENCE/problems.txt"
grep -q -F "PROBLEM: not listening: listen tcp 127.0.0.1:7415: bind: address already in use" "$EVIDENCE/problems.txt"
test "$(grep -c -F 'login entry: PROBLEM: no entry for' "$EVIDENCE/problems.txt")" -eq 2
grep -q -x '4 problem(s).' "$EVIDENCE/problems.txt"
grep -q -F "login entry $gitx: loaded from store" "$EVIDENCE/problems.txt"
box root systemctl stop verify-block

step "Store unreadable" "When the service cannot read the store's folder, status shows the store as a PROBLEM and exits 1."
box root chmod 000 /var/lib/foblet/entries
st store-error.txt
box root chmod 700 /var/lib/foblet/entries
test "$rc" -eq 1
grep -q -F 'store      PROBLEM: ' "$EVIDENCE/store-error.txt"

step "Passbolt connected" "After foblet connect passbolt, status shows the Passbolt address, its 1 entry and how long ago it was fetched."
passbolt user "$email" > /dev/null
passbolt create "$email" '{"type":"v4","name":"verify-service-status-item","username":"u","uri":"https://verify-service-status-item.example.com","password":"p"}' > /dev/null
pb-connect "$email" > /dev/null
box root foblet module rm verify-service-status-front
box root sh -c 'cat > /etc/foblet/foblet.toml' <<EOF
user = "dev"
EOF
box root foblet apply > /dev/null 2>&1 || true
st connected.txt
test "$rc" -eq 0
grep -q -E '^passbolt   https://passbolt.example.com, 1 entry, fetched [0-9a-z]+ ago$' "$EVIDENCE/connected.txt"

step "Unreadable items" "With a second Passbolt item whose secret is not what its type expects, status counts it as left out, still counts the readable item, shows no PROBLEM for it and exits 0."
passbolt create-raw "$email" '{"name":"verify-service-status-raw","username":"u","uri":"https://verify-service-status-raw.example.com","password":"this is not json"}' > /dev/null
wait_for 15 status_has 'items that could not be read and are left out: 1, see "journalctl -u foblet"'
test "$rc" -eq 0
cp "$EVIDENCE/wait-status.txt" "$EVIDENCE/unreadable.txt"
grep -q -E '^passbolt   https://passbolt.example.com, 1 entry, fetched [0-9a-z]+ ago$' "$EVIDENCE/unreadable.txt"
grep -q -x '           items that could not be read and are left out: 1, see "journalctl -u foblet"' "$EVIDENCE/unreadable.txt"
if grep -q PROBLEM "$EVIDENCE/unreadable.txt"; then exit 1; fi
box root journalctl -u foblet -o cat --no-pager | grep -q 'is left out, it cannot be read'

step "Passbolt fetch failed" "After Passbolt deletes the account, the next fetch fails: status shows 0 entries, marks the failed fetch as PROBLEM, and exits 1."
passbolt delete-user "$email" > /dev/null
wait_for 30 status_has 'PROBLEM: the last fetch failed: '
test "$rc" -eq 1
grep -q -E "^passbolt   https://passbolt.example.com, 0 entries, fetched [0-9a-z]+ ago\$" "$EVIDENCE/wait-status.txt"
grep -q -x '1 problem(s).' "$EVIDENCE/wait-status.txt"
cp "$EVIDENCE/wait-status.txt" "$EVIDENCE/fetch-failed.txt"

step "Passbolt never answered" "When the service starts and Passbolt cannot be reached, status shows the address with a PROBLEM under it and no fetch time, and exits 1."
box root sh -c 'echo "127.0.0.1 passbolt.example.com" >> /etc/hosts; systemctl restart foblet'
wait_for 30 status_has 'PROBLEM: '
st never.txt
test "$rc" -eq 1
grep -q -x 'passbolt   https://passbolt.example.com' "$EVIDENCE/never.txt"
grep -A1 -x 'passbolt   https://passbolt.example.com' "$EVIDENCE/never.txt" | tail -n 1 | grep -q -E '^           PROBLEM: '
if grep -q 'fetched' "$EVIDENCE/never.txt"; then exit 1; fi

step "Service not running" "With the service stopped, status says it is not running and exits 1."
box root systemctl stop foblet
st stopped.txt
test "$rc" -eq 1
grep -q -F 'foblet: the foblet service is not running: see "systemctl status foblet"' "$EVIDENCE/stopped.txt"
if grep -q 'has an error' "$EVIDENCE/stopped.txt"; then exit 1; fi

step "Module file broken" "With the service stopped and a module file that does not parse, status adds that a module file has an error, and exits 1."
printf 'x\n' | box put /dev/stdin /etc/foblet/modules/verify-service-status-bad.toml
box root chmod 644 /etc/foblet/modules/verify-service-status-bad.toml
st module-error.txt
test "$rc" -eq 1
grep -q -F 'the foblet service is not running' "$EVIDENCE/module-error.txt"
grep -q -F 'and a module file has an error: /etc/foblet/modules: module "verify-service-status-bad": toml' "$EVIDENCE/module-error.txt"

step "Config file broken" "With the service stopped and a config file that does not parse, status adds that the config file has an error, and exits 1."
printf 'user = \n' | box put /dev/stdin /etc/foblet/foblet.toml
box root chmod 644 /etc/foblet/foblet.toml
st config-error.txt
test "$rc" -eq 1
grep -q -F 'the foblet service is not running' "$EVIDENCE/config-error.txt"
grep -q -F 'and the config file has an error: /etc/foblet/foblet.toml: ' "$EVIDENCE/config-error.txt"
