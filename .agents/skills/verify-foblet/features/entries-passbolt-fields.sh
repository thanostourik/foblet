# Use a Passbolt item's username, password and description as a login, a front login, a Jira Cloud login and an SSH key.
# touches: internal/source/passbolt/passbolt.go
# covers: api.sock request, foblet jira api, foblet module add, foblet apply, ssh-agent List
# expects: the entry's username is the item's Username (README.md:   | part of the entry | where it is in the item |; README.md:   | --- | --- |; README.md:   | username | Username |; internal/source/passbolt/passbolt.go: fetch) -> Login item
# expects: the entry's secret is the item's Password (README.md:   | secret | Password |; internal/source/passbolt/passbolt.go: fetch) -> Login item
# expects: the entry's note is the item's Description, the encrypted one (README.md:   | note | Description (the encrypted one) |; internal/source/passbolt/passbolt.go: fetch) -> SSH key item
# expects: a login is an item whose URI is the service's address, with its username and password (README.md:   So in Passbolt:; README.md:   **A login** is an item whose URI is the service's address, with its username and password.) -> Login item
# expects: a front login is an item whose URI is the address in the module file's login, with the username and password that the sign-in takes (README.md:   **A front login** is an item whose URI is the address in the module file's `login`, with the username and password that the sign-in takes.) -> Front login item
# expects: Jira Cloud is an item whose URI is the site's address, with the account's email as the username and an API token as the password (README.md:   **Jira Cloud** is an item whose URI is the site's address, such as `https://example.atlassian.net`, with the account's email as the username and an API token as the password.) -> Jira Cloud item
# expects: the SSH key is an item whose name is in [ssh] keys, with the passphrase as its password, which may be empty, and the whole private key file as its description (README.md:   **The SSH key** is an item named `ssh-key` (or whatever name is in `[ssh] keys`). Its password field holds the key's passphrase, and may be empty. Its description holds the whole private key file, from `-----BEGIN` to `-----END`.) -> SSH key item

email=verify-entries-passbolt-fields-$(date +%s)@example.com
login_host=verify-entries-passbolt-fields-login.example.com
front_host=verify-entries-passbolt-fields-front.example.com
cloud_host=verify-entries-passbolt-fields.atlassian.net

cleanup() {
  passbolt delete-user "$email" > /dev/null 2>&1 || true
  for host in "$login_host" "$front_host" "$cloud_host"; do stub forget "$host" || true; done
}

call() {
  local out
  out=$(box dev curl -sS -w '\n%{http_code}' --unix-socket /run/foblet/api.sock "$@")
  printf '%s' "${out%$'\n'*}" > "$EVIDENCE/call-body.txt"
  printf '%s' "${out##*$'\n'}"
}
b64() { printf '%s' "$1" | base64 -w0; }
sent() { stub requests "$1" | jq -r '.[-1].headers.Authorization[0]'; }
item() { jq -n -c --arg type "$1" --arg name "$2" --arg username "$3" --arg uri "$4" --arg password "$5" --arg description "$6" '$ARGS.named'; }

step "Make items" "A Passbolt account holds a login, a front login, a Jira Cloud login and two SSH key items, and foblet connects to it."
box up > /dev/null
box dev ssh-keygen -q -t ed25519 -N verify-fields-pass -f /home/dev/key1 -C verify-fields-1
box dev ssh-keygen -q -t ed25519 -N '' -f /home/dev/key2 -C verify-fields-2
fingerprint1=$(box dev ssh-keygen -lf /home/dev/key1.pub | cut -d' ' -f2)
fingerprint2=$(box dev ssh-keygen -lf /home/dev/key2.pub | cut -d' ' -f2)
passbolt user "$email" > /dev/null
passbolt create "$email" "$(item v5 verify-entries-passbolt-fields-login login-user "https://$login_host" login-secret 'login note')" > /dev/null
passbolt create "$email" "$(item v4 verify-entries-passbolt-fields-front front-user "https://$front_host/auth-gate" front-secret '')" > /dev/null
passbolt create "$email" "$(item v5 verify-entries-passbolt-fields-cloud verify-fields@example.com "https://$cloud_host" cloud-api-token '')" > /dev/null
passbolt create "$email" "$(item v5 verify-entries-passbolt-fields-ssh '' '' verify-fields-pass "$(box dev cat /home/dev/key1)")" > /dev/null
passbolt create "$email" "$(item v5 verify-entries-passbolt-fields-ssh2 '' '' '' "$(box dev cat /home/dev/key2)")" > /dev/null
pb-connect "$email" | tee "$EVIDENCE/connect.txt"
grep -q 'it has 5 entries for this account' "$EVIDENCE/connect.txt"

step "Login item" "A request through the service socket for the address of the login item is sent with the item's username and password as Basic login."
code=$(call -H 'Foblet-Login: basic' -H "Foblet-Address: https://$login_host" "http://$login_host/")
test "$code" = 200
test "$(sent "$login_host")" = "Basic $(b64 login-user:login-secret)"
box dev foblet status > "$EVIDENCE/status-login.txt" || true

step "Front login item" "A module whose front login names the item's address makes the service send the item's username and password to the host behind it."
printf '[front]\nhosts = ["%s"]\nlogin = "https://%s/auth-gate"\ntype = "basic"\n' "$front_host" "$front_host" | box root sh -c 'cat > /root/verify-fields-front.toml'
box root foblet module add /root/verify-fields-front.toml
box dev foblet status | tee "$EVIDENCE/status-front.txt"
grep -q "login entry https://$front_host/auth-gate: loaded from passbolt" "$EVIDENCE/status-front.txt"
code=$(call "http://$front_host/")
test "$code" = 200
test "$(sent "$front_host")" = "Basic $(b64 front-user:front-secret)"

step "Jira Cloud item" "foblet jira on a Jira Cloud address logs in with the item's email as username and its password as the API token."
stub jira "$cloud_host" '{"users":{"verify-fields@example.com":"cloud-api-token"}}' > /dev/null
box dev foblet jira --url "https://$cloud_host" api GET /rest/api/2/myself | tee "$EVIDENCE/myself.json"
test "$(sent "$cloud_host")" = "Basic $(b64 verify-fields@example.com:cloud-api-token)"

step "SSH key item" "With both item names in [ssh] keys, the signer loads the key whose passphrase is the item's password and the one with an empty password, from the descriptions."
printf 'user = "dev"\n\n[ssh]\nkeys = ["verify-entries-passbolt-fields-ssh", "verify-entries-passbolt-fields-ssh2"]\n' | box root sh -c 'cat > /etc/foblet/foblet.toml'
box root foblet apply > /dev/null
box dev foblet status | tee "$EVIDENCE/status-ssh.txt"
grep -q "verify-entries-passbolt-fields-ssh  *loaded from passbolt, ssh-ed25519 $fingerprint1" "$EVIDENCE/status-ssh.txt"
grep -q "verify-entries-passbolt-fields-ssh2  *loaded from passbolt, ssh-ed25519 $fingerprint2" "$EVIDENCE/status-ssh.txt"
box dev sh -c 'SSH_AUTH_SOCK=/run/foblet/ssh.sock ssh-add -l' | tee "$EVIDENCE/ssh-add.txt"
grep -q "$fingerprint1" "$EVIDENCE/ssh-add.txt"
grep -q "$fingerprint2" "$EVIDENCE/ssh-add.txt"
