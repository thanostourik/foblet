# Use Bitwarden items, the account's own and those of a collection it can only read, as a login, a front login, a Jira Cloud login and SSH keys.
# touches: internal/source/bitwarden/bitwarden.go internal/source/bitwarden/crypto.go
# covers: api.sock request, foblet jira api, foblet module add, foblet apply, ssh-agent List, foblet list, foblet status
# expects: foblet reads every item the account can see, its own and those of its organizations through the collections it can open (README.md:   foblet reads every item the connected account can see: its own, and those of the organizations it belongs to, through the collections it can open. Items in the trash or the archive are left out.; internal/source/bitwarden/bitwarden.go: read, internal/source/bitwarden/bitwarden.go: organizationKey, internal/source/bitwarden/crypto.go: decryptRSA, internal/source/bitwarden/crypto.go: privateKey) -> Make items, Front login item
# expects: items in the trash or the archive are left out (README.md:   foblet reads every item the connected account can see: its own, and those of the organizations it belongs to, through the collections it can open. Items in the trash or the archive are left out.; internal/source/bitwarden/bitwarden.go: read) -> Left out
# expects: an address matches the login that has it as one of its URIs, whatever the case and the slash at the end (README.md:   | an address, such as `https://jira.example.com` | the login that has this address as one of its URIs. Upper and lower case and a slash at the end do not matter. |; internal/source/bitwarden/bitwarden.go: readItem) -> Login item
# expects: a name matches the item with this name, whatever the case (README.md:   | a name, such as `ssh-key` | the item with this name. Upper and lower case do not matter. |) -> SSH key items
# expects: a login gives its username, password and notes (README.md:   | Login | Username | Password | Notes |; internal/source/bitwarden/bitwarden.go: readItem) -> Login item
# expects: a secure note gives its notes as the note (README.md:   | Secure note | | | Notes |; internal/source/bitwarden/bitwarden.go: readItem) -> SSH key items
# expects: an SSH key item gives its private key as the note (README.md:   | SSH key | | | the private key |; internal/source/bitwarden/bitwarden.go: readItem) -> SSH key items
# expects: cards and identities are not used (README.md:   Cards and identities are not used. So in Bitwarden:; internal/source/bitwarden/bitwarden.go: read) -> Left out
# expects: a login, a front login or Jira Cloud is a login whose URI is the address (README.md:   **A login, a front login or Jira Cloud** is a login whose URI is the address, as for Passbolt.) -> Login item, Front login item, Jira Cloud item
# expects: the SSH key is an SSH key item or a secure note named in [ssh] keys (README.md:   **The SSH key** is an item named `ssh-key` (or whatever name is in `[ssh] keys`): an SSH key item, or a secure note whose notes hold the whole private key file. Bitwarden's SSH keys have no passphrase.) -> SSH key items
# expects: an item with a key of its own is decrypted with that key (internal/source/bitwarden/bitwarden.go: readItem, internal/source/bitwarden/crypto.go: symmetricKey) -> Front login item
# expects: an address whose checksum does not match is left out of the item (internal/source/bitwarden/bitwarden.go: readItem, internal/source/bitwarden/bitwarden.go: uriChecksum) -> Checksum mismatch
# expects: a field encrypted without its integrity check, under a key that has one, is unreadable (internal/source/bitwarden/crypto.go: decrypt) -> Unsigned item
# expects: an item foblet cannot decrypt is left out and status counts it (README.md:   If two items match the same address or name, foblet uses neither and `foblet status` says so. An item that foblet cannot decrypt is left out, and `foblet status` counts it.; internal/source/bitwarden/bitwarden.go: read) -> Unreadable item
# expects: two items for one address are both left unused and status says so (README.md:   If two items match the same address or name, foblet uses neither and `foblet status` says so. An item that foblet cannot decrypt is left out, and `foblet status` counts it.; internal/source/source.go: Find) -> Two items match
# expects: a lookup found in Bitwarden says it was loaded from bitwarden (internal/service/service.go: lookup) -> Front login item, SSH key items

t=$(date +%s)
owner=verify-entries-bitwarden-fields-1-$t@example.com
bot=verify-entries-bitwarden-fields-2-$t@example.com
org=verify-entries-bitwarden-fields
p=verify-entries-bitwarden-fields
login_host=$p-login.example.com
front_host=$p-front.example.com
cloud_host=$p.atlassian.net
dup_host=$p-dup.example.com

cleanup() {
  vaultwarden delete-user "$bot" > /dev/null 2>&1 || true
  vaultwarden delete-user "$owner" > /dev/null 2>&1 || true
  for host in "$login_host" "$front_host" "$cloud_host" "$dup_host"; do stub forget "$host" || true; done
}
call() {
  local out
  out=$(box dev curl -sS -w '\n%{http_code}' --unix-socket /run/foblet/api.sock "$@")
  printf '%s' "${out%$'\n'*}" > "$EVIDENCE/call-body.txt"
  printf '%s' "${out##*$'\n'}"
}
b64() { printf '%s' "$1" | base64 -w0; }
sent() { stub requests "$1" | jq -r '.[-1].headers.Authorization[0]'; }
count() { stub requests "$1" | jq length; }
login() { jq -n -c --arg name "$1" --arg username "$2" --arg password "$3" --arg uri "$4" --arg notes "$5" '{type: "login", name: $name, username: $username, password: $password, uris: [$uri], notes: $notes}'; }

step "Make items" "A bot account with read-only access to an organization's collection has its own login and note; the collection has a front login with an item key, a Jira Cloud login and an SSH key item; foblet connects as the bot."
box up > /dev/null
box dev ssh-keygen -q -t ed25519 -N '' -f /home/dev/key1 -C verify-bw-fields-1
box dev ssh-keygen -q -t ed25519 -N '' -f /home/dev/key2 -C verify-bw-fields-2
fingerprint1=$(box dev ssh-keygen -lf /home/dev/key1.pub | cut -d' ' -f2)
fingerprint2=$(box dev ssh-keygen -lf /home/dev/key2.pub | cut -d' ' -f2)
vaultwarden user "$owner" > /dev/null
vaultwarden user "$bot" argon2 > /dev/null
vaultwarden org "$owner" "$org" "$org-collection"
vaultwarden member "$owner" "$org" "$bot" read-only
vaultwarden create "$bot" "$(login "$p-login" login-user login-secret "https://Verify-Entries-Bitwarden-Fields-Login.example.com/" 'login note')" > /dev/null
vaultwarden create "$bot" "$(jq -n -c --arg name "$p-note-key" --arg notes "$(box dev cat /home/dev/key1)" '{type: "note", name: $name, notes: $notes}')" > /dev/null
vaultwarden create "$owner" "$(login "$p-front" front-user front-secret "https://$front_host/auth-gate" '' | jq -c --arg org "$org" '. + {org: $org, item_key: true}')" > /dev/null
vaultwarden create "$owner" "$(login "$p-cloud" verify-bw-fields@example.com cloud-api-token "https://$cloud_host" '' | jq -c --arg org "$org" '. + {org: $org}')" > /dev/null
vaultwarden create "$owner" "$(jq -n -c --arg name "$p-ssh-key" --arg key "$(box dev cat /home/dev/key2)" --arg org "$org" '{type: "ssh", name: $name, private_key: $key, org: $org, item_key: true}')" > /dev/null
vaultwarden create "$bot" "{\"type\":\"card\",\"name\":\"$p-card\",\"username\":\"card holder\",\"password\":\"4111111111111111\"}" > /dev/null
trashed=$(vaultwarden create "$bot" "$(login "$p-trashed" trash-user trash-secret "https://$p-trash.example.com" '')")
vaultwarden trash "$bot" "$trashed"
archived=$(vaultwarden create "$bot" "$(login "$p-archived" archive-user archive-secret "https://$p-archive.example.com" '')")
vaultwarden archive "$bot" "$archived"
vaultwarden create "$owner" "$(login "$p-owner-only" owner-user owner-secret "https://$p-owner.example.com" '')" > /dev/null
bw-connect "$bot" | tee "$EVIDENCE/connect.txt"
grep -q 'it has 5 entries for this account' "$EVIDENCE/connect.txt"

step "Login item" "A request for the login's address, in other case and without the slash, is sent with the item's username and password as Basic login."
code=$(call -H 'Foblet-Login: basic' -H "Foblet-Address: https://$login_host" "http://$login_host/")
test "$code" = 200
test "$(sent "$login_host")" = "Basic $(b64 login-user:login-secret)"

step "Front login item" "A module whose front login is the collection item's address, an item with a key of its own, makes the service send that item's username and password; status says it was loaded from bitwarden."
printf '[front]\nhosts = ["%s"]\nlogin = "https://%s/auth-gate"\ntype = "basic"\n' "$front_host" "$front_host" | box root sh -c 'cat > /root/verify-bw-front.toml'
box root foblet module add /root/verify-bw-front.toml
box dev foblet status > "$EVIDENCE/status-front.txt" || true
grep -q "login entry https://$front_host/auth-gate: loaded from bitwarden" "$EVIDENCE/status-front.txt"
test "$(call "http://$front_host/")" = 200
test "$(sent "$front_host")" = "Basic $(b64 front-user:front-secret)"

step "Jira Cloud item" "foblet jira on the Jira Cloud address logs in with the collection item's email as username and its password as the API token."
stub jira "$cloud_host" '{"users":{"verify-bw-fields@example.com":"cloud-api-token"}}' > /dev/null
box dev foblet jira --url "https://$cloud_host" api GET /rest/api/2/myself > "$EVIDENCE/myself.json"
test "$(sent "$cloud_host")" = "Basic $(b64 verify-bw-fields@example.com:cloud-api-token)"

step "SSH key items" "With the secure note and the SSH key item in [ssh] keys, named in other case, the signer loads both keys from bitwarden."
printf 'user = "dev"\n\n[ssh]\nkeys = ["%s", "%s"]\n' "$(tr a-z A-Z <<< "$p-note-key")" "$p-ssh-key" | box root sh -c 'cat > /etc/foblet/foblet.toml'
box root foblet apply > /dev/null
box dev foblet status > "$EVIDENCE/status-ssh.txt" || true
grep -q "loaded from bitwarden, ssh-ed25519 $fingerprint1" "$EVIDENCE/status-ssh.txt"
grep -q "$p-ssh-key  *loaded from bitwarden, ssh-ed25519 $fingerprint2" "$EVIDENCE/status-ssh.txt"
box dev sh -c 'SSH_AUTH_SOCK=/run/foblet/ssh.sock ssh-add -l' > "$EVIDENCE/ssh-add.txt"
grep -q "$fingerprint1" "$EVIDENCE/ssh-add.txt"
grep -q "$fingerprint2" "$EVIDENCE/ssh-add.txt"

step "Left out" "The card, the item in the trash, the archived item and the owner's own item are not listed, the five others are, and status counts nothing unreadable."
box dev foblet list > "$EVIDENCE/list.txt"
test "$(grep -c '^bitwarden ' "$EVIDENCE/list.txt")" -eq 5
grep -q -x "bitwarden $p-front  https://$front_host/auth-gate" "$EVIDENCE/list.txt"
for missing in "$p-card" "$p-trashed" "$p-archived" "$p-owner-only"; do
  if grep -q "$missing" "$EVIDENCE/list.txt"; then echo "$missing is listed"; exit 1; fi
done
if grep -q 'could not be read' "$EVIDENCE/status-ssh.txt"; then echo "status counts unreadable items"; exit 1; fi

step "Unreadable item" "A collection item whose encrypted fields are damaged is left out and counted in status, and the journal names it; the other items stay."
bad=$(vaultwarden create "$owner" "$(login "$p-damaged" u s "https://$p-damaged.example.com" '' | jq -c --arg org "$org" '. + {org: $org, corrupt: true}')")
wait_for 20 sh -c "box dev foblet status > '$EVIDENCE/status-unreadable.txt'; grep -q 'could not be read and are left out: 1' '$EVIDENCE/status-unreadable.txt'"
box root journalctl -u foblet -o cat > "$EVIDENCE/journal.txt"
grep -q "bitwarden: item $bad is left out, it cannot be read: its check failed" "$EVIDENCE/journal.txt"
test "$(box dev foblet list | grep -c '^bitwarden ')" -eq 5

step "Unsigned item" "A collection item whose fields carry no integrity check (type 0) is left out as unreadable, and the journal says why."
unsigned=$(vaultwarden create "$owner" "$(login "$p-unsigned" u s "https://$p-unsigned.example.com" '' | jq -c --arg org "$org" '. + {org: $org, unsigned: true}')")
wait_for 20 sh -c "box dev foblet status > '$EVIDENCE/status-unsigned.txt'; grep -q 'could not be read and are left out: 2' '$EVIDENCE/status-unsigned.txt'"
box root journalctl -u foblet -o cat > "$EVIDENCE/journal-unsigned.txt"
grep -q "bitwarden: item $unsigned is left out, it cannot be read: Bitwarden encryption type 0 does not fit its key" "$EVIDENCE/journal-unsigned.txt"
test "$(box dev foblet list | grep -c '^bitwarden ')" -eq 5

step "Checksum mismatch" "A login whose URI does not match its checksum is listed without that URI, and a request for the address finds no entry."
vaultwarden create "$owner" "$(login "$p-swapped" u s "https://$p-swapped.example.com" '' | jq -c --arg org "$org" '. + {org: $org, item_key: true, bad_checksum: true}')" > /dev/null
wait_for 20 sh -c "box dev foblet list > '$EVIDENCE/list-swapped.txt'; grep -q -x 'bitwarden $p-swapped' '$EVIDENCE/list-swapped.txt'"
box root journalctl -u foblet -o cat | grep -q 'an address of item .* is left out, it does not match its checksum'
code=$(call -H 'Foblet-Login: basic' -H "Foblet-Address: https://$p-swapped.example.com" "http://$p-swapped.example.com/")
test "$code" != 200
grep -q "no entry for \"https://$p-swapped.example.com\" in the store or in Bitwarden" "$EVIDENCE/call-body.txt"

step "Two items match" "A second login for the login's address makes the lookup refuse with Bitwarden's name, and nothing is sent."
vaultwarden create "$owner" "$(login "$p-login-two" u2 s2 "https://$login_host" '' | jq -c --arg org "$org" '. + {org: $org}')" > /dev/null
wait_for 20 sh -c "box dev foblet list | grep -q '$p-login-two'"
before=$(count "$login_host")
code=$(call -H 'Foblet-Login: basic' -H "Foblet-Address: https://$login_host" "http://$login_host/")
test "$code" != 200
grep -q "Bitwarden has 2 items for \"https://$login_host\": keep one, or save the one to use with \"foblet set\"" "$EVIDENCE/call-body.txt"
test "$(count "$login_host")" -eq "$before"
