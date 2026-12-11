# Configure a local address in foblet.toml, apply it, and see it listen on 127.0.0.1 and [::1], move, restart and stop with the file.
# touches: internal/address/address.go
# expects: the config file configures the machine, and its address sections are read by the running service (README.md: ## The config file) -> Configure address
# expects: the config file is written by root, readable by everyone, and holds no secret (README.md:   `/etc/foblet/foblet.toml` is written by root and readable by everyone. It holds no secret.) -> Config file, Configure address
# expects: [address.<name>] makes one local address, listed by its name (README.md:   `[address.<name>]`: one local address, for a git server over HTTPS. The name is yours to choose.) -> Configure address
# expects: upstream is the real service the local address sends its requests to (README.md:   `upstream`: the real service, `https://host` or `https://host/path`.) -> Configure address, Listen on loopback
# expects: port is the local address's port, listened on 127.0.0.1 and [::1] only, written as its own port = <number> line (README.md:   `port`: the port of the local address. It listens on `127.0.0.1` and `[::1]` only. Write it on its own line as `port = <number>`: other tools read these lines.; internal/address/address.go: Start) -> Configure address, Listen on loopback
# expects: a change of the file takes effect only after foblet apply (README.md:   After every change to the file, run `sudo foblet apply`.) -> Apply after change
# expects: a listener that cannot open is kept as the address's error and shown by status, while the other loopback listener still serves (internal/address/address.go: Start, internal/address/address.go: Status) -> Port busy
# expects: apply opens again a listener that failed before, and the error is cleared (internal/address/address.go: Start) -> Port freed
# expects: a machine without IPv6 still gets the 127.0.0.1 listener, with no error (internal/address/address.go: Start) -> IPv6 off
# expects: an address that the new config no longer has stops listening (internal/address/address.go: Stop) -> Apply after change, Remove address
# expects: an address whose config is unchanged keeps its listener and its connections across apply (internal/address/address.go: Same) -> Keep unchanged
# expects: an address whose upstream changed is stopped and replaced by a new one (internal/address/address.go: Same, internal/address/address.go: Stop) -> Replace changed address
# expects: an address whose configured user changed is stopped and replaced by one for the new user (internal/address/address.go: Same, internal/address/address.go: Stop) -> Replace on new user
# expects: status lists the address with its local address, upstream and login, and where its login entry is loaded from (internal/address/address.go: Status) -> Configure address
# expects: status reports a login entry that does not exist (internal/address/address.go: Status) -> Configure address
# expects: the store is not encrypted: root reads every secret, and format.json says the store is not sealed (README.md:   **Root can read everything foblet holds.** So can anyone who takes the disk out of a machine whose disk is not encrypted, unless the store is sealed: a machine that starts with nobody typing has to keep something on its own disk. A sealed store protects a machine that is switched off. It does not protect against root on a running, unlocked machine, who can read the service's memory.) -> Root reads store
# expects: foblet documents its limits (README.md: ## Limits) -> Root reads store, Linux only
# expects: foblet runs on Linux only: a Linux program for a Linux machine (README.md:   **Linux only.** A Windows version is planned. macOS is not.) -> Linux only
# expects: the Passbolt account must not ask for a second login step (README.md:   **The Passbolt account must not ask for a second login step (MFA).**) -> MFA account refused

name=verify-forward-address-config
host=verify-forward-address-config.example.com
host2=verify-forward-address-config-2.example.com
host3=verify-forward-address-config-3.example.com
host4=verify-forward-address-config-4.example.com
secret=verify-forward-address-config-secret-1

mfa=verify-forward-address-config-mfa-$(date +%s)@example.com

cleanup() { passbolt delete-user "$mfa" > /dev/null 2>&1 || true; box rm || true; }

# the address answers: the echo upstream sends 200
listening() { box dev curl -s -f -o /dev/null --max-time 10 "$@"; }
# nothing listens there: curl exit 7
refused() {
  local rc=0
  box dev curl -s -o /dev/null --max-time 5 "$@" || rc=$?
  test "$rc" -eq 7
}
entry() { printf '%s\n' "$secret" | box root foblet set "https://$1" --username verify-forward-address-config-user --secret-file - > /dev/null; }
# keepalive <port> <command>: root opens a connection to the address, sends a request (foblet refuses root with 403),
# runs the command, and sends a second request on the same connection: it prints both statuses, or "closed"
keepalive='trap "" PIPE
port=$1
exec 3<>/dev/tcp/127.0.0.1/$port
req() { printf "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n" >&3; }
status() { local line; while IFS= read -r -t 5 line <&3; do case $line in HTTP/1.1*) echo "$line"; return 0;; esac; done; echo closed; return 0; }
req; status
eval "$2" < /dev/null
req 2> /dev/null || true; status'

step "Config file" "A fresh box's foblet.toml is owned by root with mode 644, the configured user can read it, and it has no address yet."
box up > /dev/null
test "$(box root stat -c '%a %U' /etc/foblet/foblet.toml)" = "644 root"
box dev cat /etc/foblet/foblet.toml > "$EVIDENCE/foblet-fresh.toml"
grep -q -x 'user = "dev"' "$EVIDENCE/foblet-fresh.toml"
if grep -q 'address' "$EVIDENCE/foblet-fresh.toml"; then exit 1; fi

step "Configure address" "An [address.<name>] section with a port line, applied, makes status list the address with its local address, upstream and login; status reports the missing login entry until one is saved, and the file never holds the secret."
box root sh -c 'cat >> /etc/foblet/foblet.toml' << EOF

[address.$name]
upstream = "https://$host"
port = 7412
login = "basic"
git = true
EOF
box dev cat /etc/foblet/foblet.toml > "$EVIDENCE/foblet.toml"
grep -q -x 'port = 7412' "$EVIDENCE/foblet.toml"
box root foblet apply
rc=0
box dev foblet status > "$EVIDENCE/status-noentry.txt" || rc=$?
test "$rc" -eq 1
grep -q -x "  $name http://127.0.0.1:7412 -> https://$host (basic)" "$EVIDENCE/status-noentry.txt"
grep -q -F "login entry: PROBLEM: no entry for \"https://$host\" in the store, and no password manager is connected" "$EVIDENCE/status-noentry.txt"
entry "$host"
box dev foblet status > "$EVIDENCE/status.txt"
grep -q -x "  $name http://127.0.0.1:7412 -> https://$host (basic)" "$EVIDENCE/status.txt"
grep -q -F "login entry https://$host: loaded from store" "$EVIDENCE/status.txt"
box dev cat /etc/foblet/foblet.toml > "$EVIDENCE/foblet.toml"
if grep -q "$secret" "$EVIDENCE/foblet.toml"; then exit 1; fi

step "Listen on loopback" "The address answers on 127.0.0.1 and on [::1] with the upstream's answer, and refuses on the box's own network address."
box dev curl -s -f --max-time 10 http://127.0.0.1:7412/x > "$EVIDENCE/v4.json"
jq -e --arg h "$host" '.host == $h and .path == "/x"' "$EVIDENCE/v4.json" > /dev/null
box dev curl -s -f -g --max-time 10 "http://[::1]:7412/x" > "$EVIDENCE/v6.json"
jq -e --arg h "$host" '.host == $h and .path == "/x"' "$EVIDENCE/v6.json" > /dev/null
ip=$(docker inspect -f "{{(index .NetworkSettings.Networks \"$VERIFY_NETWORK\").IPAddress}}" "$(box name)")
test -n "$ip"
refused "http://$ip:7412/x"

step "Apply after change" "A new port in the file changes nothing until foblet apply; after it the new port answers and the old port is closed."
box root sed -i 's/^port = 7412$/port = 7414/' /etc/foblet/foblet.toml
listening http://127.0.0.1:7412/x
refused http://127.0.0.1:7414/x
box root foblet apply
wait_for 10 box dev curl -s -f -o /dev/null http://127.0.0.1:7414/x
refused http://127.0.0.1:7412/x

step "Keep unchanged" "foblet apply with an unchanged file leaves the address's listener alone: a connection opened before it still gets an answer."
printf '%s\n' "$keepalive" | box root bash -s -- 7414 "foblet apply" > "$EVIDENCE/keep.txt"
test "$(grep -c '^HTTP/1.1 403' "$EVIDENCE/keep.txt")" -eq 2

step "Replace changed address" "A changed upstream makes apply close the old listener's connection and start a new address, whose status and answers name the new upstream."
entry "$host2"
printf '%s\n' "$keepalive" | box root bash -s -- 7414 "sed -i 's#^upstream = .*#upstream = \"https://$host2\"#' /etc/foblet/foblet.toml; foblet apply" > "$EVIDENCE/replace.txt"
grep -q '^HTTP/1.1 403' "$EVIDENCE/replace.txt"
grep -q -x 'closed' "$EVIDENCE/replace.txt"
wait_for 10 box dev curl -s -f -o /dev/null http://127.0.0.1:7414/x
box dev curl -s -f http://127.0.0.1:7414/x > "$EVIDENCE/replaced.json"
jq -e --arg h "$host2" '.host == $h' "$EVIDENCE/replaced.json" > /dev/null
box dev foblet status | grep -q -x "  $name http://127.0.0.1:7414 -> https://$host2 (basic)"

step "Replace on new user" "Changing the configured user makes apply replace the address: the old connection is closed, the new user is let in and the old user is refused."
printf '%s\n' "$keepalive" | box root bash -s -- 7414 "sed -i 's#^user = .*#user = \"other\"#' /etc/foblet/foblet.toml; foblet apply" > "$EVIDENCE/user.txt"
grep -q -x 'closed' "$EVIDENCE/user.txt"
wait_for 10 box other curl -s -f -o /dev/null http://127.0.0.1:7414/x
test "$(box dev curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:7414/x)" = 403
box root sed -i 's#^user = .*#user = "dev"#' /etc/foblet/foblet.toml
box root foblet apply
wait_for 10 box dev curl -s -f -o /dev/null http://127.0.0.1:7414/x

step "Port busy" "When another program holds 127.0.0.1's port, apply still starts the address on [::1], and status reports that it is not listening."
entry "$host3"
box root sh -c 'cat >> /etc/foblet/foblet.toml' << EOF

[address.$name-busy]
upstream = "https://$host3"
port = 7415
login = "basic"
git = true
EOF
box root systemd-run --quiet --unit verify-forward-address-config-busy git daemon --listen=127.0.0.1 --port=7415 --base-path=/tmp
wait_for 10 box root systemctl is-active --quiet verify-forward-address-config-busy
box root foblet apply
rc=0
box dev foblet status > "$EVIDENCE/status-busy.txt" || rc=$?
test "$rc" -eq 1
grep -q -F 'not listening: listen tcp 127.0.0.1:7415: bind: address already in use' "$EVIDENCE/status-busy.txt"
wait_for 10 box dev curl -s -f -g -o /dev/null "http://[::1]:7415/x"

step "Port freed" "After the other program lets go of the port, apply opens the missing listener and status no longer reports an error."
box root systemctl stop verify-forward-address-config-busy
box root foblet apply
wait_for 10 box dev curl -s -f -o /dev/null http://127.0.0.1:7415/x
box dev foblet status > "$EVIDENCE/status-freed.txt"
if grep -q 'not listening' "$EVIDENCE/status-freed.txt"; then exit 1; fi

step "IPv6 off" "On a machine whose loopback has no IPv6, an address still listens on 127.0.0.1 and status reports no error."
box root sh -c 'echo 1 > /proc/sys/net/ipv6/conf/lo/disable_ipv6'
entry "$host4"
box root sh -c 'cat >> /etc/foblet/foblet.toml' << EOF

[address.$name-v4]
upstream = "https://$host4"
port = 7416
login = "basic"
git = true
EOF
box root foblet apply
wait_for 10 box dev curl -s -f -o /dev/null http://127.0.0.1:7416/x
refused -g "http://[::1]:7416/x"
box dev foblet status > "$EVIDENCE/status-v4.txt"
if grep -q 'not listening' "$EVIDENCE/status-v4.txt"; then exit 1; fi
grep -q -x "  $name-v4 http://127.0.0.1:7416 -> https://$host4 (basic)" "$EVIDENCE/status-v4.txt"

step "Remove address" "A file without any address makes apply close every address's listener, and status says none is configured."
printf 'user = "dev"\n\n[ssh]\nkeys = []\n' | box root sh -c 'cat > /etc/foblet/foblet.toml'
box root foblet apply
refused http://127.0.0.1:7414/x
refused http://127.0.0.1:7415/x
refused http://127.0.0.1:7416/x
box dev foblet status > "$EVIDENCE/status-none.txt"
sed -n '/^addresses/,$p' "$EVIDENCE/status-none.txt" | grep -q -x '  none configured'

step "Root reads store" "Root reads the saved secret in plain text from the store's files, and format.json says the store is not sealed."
box root sh -c 'cat /var/lib/foblet/entries/*' > "$EVIDENCE/stored.json"
jq -e -s --arg s "$secret" 'any(.[]; .secret == $s)' "$EVIDENCE/stored.json" > /dev/null
box root cat /var/lib/foblet/format.json > "$EVIDENCE/format.json"
jq -e '.sealing == "none"' "$EVIDENCE/format.json" > /dev/null

step "Linux only" "The box is Linux and the installed foblet is a Linux (ELF) program."
test "$(box root uname -s)" = Linux
test "$(box root sh -c 'head -c 4 /usr/local/bin/foblet | tail -c 3')" = ELF

step "MFA account refused" "A Passbolt account that asks for a one-time code after each login cannot be connected: foblet connect fails and saves nothing."
passbolt user "$mfa" > /dev/null
passbolt require-totp "$mfa" > /dev/null
rc=0
pb-connect "$mfa" > "$EVIDENCE/mfa-connect.txt" 2>&1 || rc=$?
test "$rc" -ne 0
grep -q -F 'nothing was saved: Passbolt login at https://passbolt.example.com failed: getting CSRF Token: MFA callback is not defined' "$EVIDENCE/mfa-connect.txt"
box dev foblet status | grep -q 'source  *not connected'
