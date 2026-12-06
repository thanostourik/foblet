# Define local addresses for git servers in the config file, and see foblet apply refuse each wrong setting.
# touches: internal/config/config.go
# expects: [address.<name>] is one local address for a git server over HTTPS, and the name is the user's choice (README.md:   `[address.<name>]`: one local address, for a git server over HTTPS. The name is yours to choose.) -> Basic login, Bearer login
# expects: upstream is the real service, https://host or https://host/path (README.md:   `upstream`: the real service, `https://host` or `https://host/path`.) -> Basic login, Refuse upstream
# expects: port is the port of the local address, which listens on 127.0.0.1 and [::1] only (README.md:   `port`: the port of the local address. It listens on `127.0.0.1` and `[::1]` only. Write it on its own line as `port = <number>`: other tools read these lines.; internal/config/config.go: Local) -> Local port
# expects: login says how the login is added (README.md:   `login`: how the login is added.) -> Basic login, Bearer login
# expects: basic adds the entry's username and secret as an HTTP Basic login (README.md:   `basic`: the entry's username and secret, as an HTTP Basic login.) -> Basic login
# expects: bearer adds the entry's secret as a Bearer token (README.md:   `bearer`: the entry's secret, as a Bearer token.) -> Bearer login
# expects: git = true makes git send every request for upstream to the local address (README.md:   `git`: must be `true`: local addresses are only for git. It makes git send every request for `upstream` to the local address. Other programs reach a service through the service socket.) -> Basic login, Bearer login
# expects: an address uses the entry whose address is its upstream, without a trailing slash (README.md:   **Which entry an address uses.** The one whose address is `upstream`: in the example above, `https://gitlab.example.com`.; internal/config/config.go: LoginKey) -> Basic login
# expects: an upstream that is not an http or https address with a host and no query, fragment or user is refused (internal/config/config.go: validate) -> Refuse upstream
# expects: a port outside 1 to 65535 is refused (internal/config/config.go: validate) -> Refuse port
# expects: a port already used by another address is refused (internal/config/config.go: validate) -> Refuse duplicate port
# expects: a login other than basic or bearer is refused (internal/config/config.go: validate) -> Refuse login
# expects: an address without git = true is refused (internal/config/config.go: validate) -> Refuse git
# expects: addresses are checked in name order, so the first bad address by name is the one reported (internal/config/config.go: AddressNames) -> Refuse in name order

cleanup() {
  stub forget git-setup-config-addresses-a.example.com || true
  stub forget git-setup-config-addresses-b.example.com || true
  stub sh 'rm -rf /data/git/git-setup-config-addresses-a.example.com /data/git/git-setup-config-addresses-b.example.com' || true
}
cleanup
cfg() { printf '%s' "$1" | box root sh -c 'cat > /etc/foblet/foblet.toml'; }
user_line=$'user = "dev"\n'
block() { printf '\n[address.%s]\nupstream = "%s"\nport = %s\nlogin = "%s"\ngit = %s\n' "$@"; }
ha=git-setup-config-addresses-a.example.com
hb=git-setup-config-addresses-b.example.com
na=verify-setup-config-addresses-basic
nb=verify-setup-config-addresses-bearer
n=verify-setup-config-addresses-x
refuse() {
  local label=$1 body=$2 message=$3 before after
  before=$(box root cksum /etc/foblet/gitconfig)
  cfg "$body"
  if box root foblet apply > "$EVIDENCE/refuse-$label.txt" 2>&1; then echo "apply accepted $label"; exit 1; fi
  grep -q -F -- "/etc/foblet/foblet.toml: $message" "$EVIDENCE/refuse-$label.txt"
  after=$(box root cksum /etc/foblet/gitconfig)
  test "$before" = "$after"
}

step "Basic login" "An address whose upstream ends in a slash, with a basic login, makes dev's git reach the stub through the local address, and the stub receives the entry's username and secret as a Basic login."
box up > /dev/null
stub git-host "$ha" basic verify-user:verify-pw
stub git-repo "$ha" repo-a
printf 'verify-pw\n' | box root foblet set "https://$ha" --username verify-user --secret-file - > /dev/null
printf 'verify-token\n' | box root foblet set "https://$hb" --secret-file - > /dev/null
stub git-host "$hb" bearer verify-token
stub git-repo "$hb" repo-b
cfg "$user_line$(block "$na" "https://$ha/" 7601 basic true)$(block "$nb" "https://$hb" 7602 bearer true)"
box root foblet apply > "$EVIDENCE/apply-1.txt" 2>&1
box root foblet status > "$EVIDENCE/status.txt"
grep -q "  $na  *http://127.0.0.1:7601 -> https://$ha/ (basic)" "$EVIDENCE/status.txt"
grep -q "login entry https://$ha: loaded from store" "$EVIDENCE/status.txt"
box dev git ls-remote "https://$ha/repo-a.git" > "$EVIDENCE/ls-remote-a.txt"
grep -q 'refs/heads/main' "$EVIDENCE/ls-remote-a.txt"
stub requests "$ha" > "$EVIDENCE/requests-a.json"
basic=$(printf 'verify-user:verify-pw' | base64)
jq -e --arg h "Basic $basic" 'any(.[]; .headers.Authorization[0] == $h)' "$EVIDENCE/requests-a.json" > /dev/null

step "Bearer login" "The bearer address makes dev's git reach the stub with the entry's secret as a Bearer token."
grep -q "  $nb  *http://127.0.0.1:7602 -> https://$hb (bearer)" "$EVIDENCE/status.txt"
box dev git ls-remote "https://$hb/repo-b.git" > "$EVIDENCE/ls-remote-b.txt"
grep -q 'refs/heads/main' "$EVIDENCE/ls-remote-b.txt"
stub requests "$hb" > "$EVIDENCE/requests-b.json"
jq -e 'any(.[]; .headers.Authorization[0] == "Bearer verify-token")' "$EVIDENCE/requests-b.json" > /dev/null

step "Local port" "The local address answers on 127.0.0.1 and [::1] and not on the box's own address."
code() { box dev curl -s -m 5 -o /dev/null -w '%{http_code}' "$1" || true; }
test "$(code 'http://127.0.0.1:7601/repo-a.git/info/refs?service=git-upload-pack')" = 200
test "$(code 'http://[::1]:7601/repo-a.git/info/refs?service=git-upload-pack')" = 200
ip=$(box root hostname -i | cut -d' ' -f1)
test -n "$ip"
test "$(code "http://$ip:7601/repo-a.git/info/refs?service=git-upload-pack")" = 000

step "Refuse upstream" "apply refuses an upstream that is not https://host or https://host/path, names the address and the bad value, and changes nothing."
i=0
for bad in ftp://verify.example.com verify.example.com https:// 'https://verify.example.com/p?x=1' 'https://verify.example.com/#f' 'https://u@verify.example.com'; do
  i=$((i + 1))
  refuse "upstream-$i" "$user_line$(block "$n" "$bad" 7611 basic true)" "[address.$n]: \"upstream\" must look like https://host or https://host/path, got \"$bad\""
done
refuse upstream-none "$user_line"$'\n'"[address.$n]"$'\nport = 7611\nlogin = "basic"\ngit = true\n' "[address.$n]: \"upstream\" must look like https://host or https://host/path, got \"\""

step "Refuse port" "apply refuses a port of 0, a missing port and a port above 65535."
refuse port-0 "$user_line$(block "$n" https://verify.example.com 0 basic true)" "[address.$n]: \"port\" must be between 1 and 65535"
refuse port-high "$user_line$(block "$n" https://verify.example.com 65536 basic true)" "[address.$n]: \"port\" must be between 1 and 65535"
refuse port-none "$user_line"$'\n'"[address.$n]"$'\nupstream = "https://verify.example.com"\nlogin = "basic"\ngit = true\n' "[address.$n]: \"port\" must be between 1 and 65535"

step "Refuse duplicate port" "apply refuses a second address on a port another address already uses, and names both."
refuse port-twice "$user_line$(block "$n-a" https://verify-a.example.com 7612 basic true)$(block "$n-b" https://verify-b.example.com 7612 bearer true)" "[address.$n-b]: port 7612 is already used by [address.$n-a]"

step "Refuse login" "apply refuses a login that is not basic or bearer, or is missing."
refuse login-token "$user_line$(block "$n" https://verify.example.com 7613 token true)" "[address.$n]: \"login\" must be \"basic\" or \"bearer\", got \"token\""
refuse login-none "$user_line"$'\n'"[address.$n]"$'\nupstream = "https://verify.example.com"\nport = 7613\ngit = true\n' "[address.$n]: \"login\" must be \"basic\" or \"bearer\", got \"\""

step "Refuse git" "apply refuses an address with git = false or no git setting, with a hint to add git = true."
refuse git-false "$user_line$(block "$n" https://verify.example.com 7614 basic false)" "[address.$n]: local addresses are only for git: add git = true"
refuse git-none "$user_line"$'\n'"[address.$n]"$'\nupstream = "https://verify.example.com"\nport = 7614\nlogin = "basic"\n' "[address.$n]: local addresses are only for git: add git = true"

step "Refuse in name order" "With two bad addresses, apply reports the first by name every time, not a random one."
for round in 1 2 3 4 5 6; do
  refuse "order-$round" "$user_line$(block "$n-b" https://verify.example.com 0 basic true)$(block "$n-a" https://verify.example.com 7615 token true)" "[address.$n-a]: \"login\" must be \"basic\" or \"bearer\", got \"token\""
done
