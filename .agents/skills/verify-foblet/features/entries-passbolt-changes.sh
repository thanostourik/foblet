# Edit any field or the type of a Passbolt item, delete it or repair it, and foblet shows it after its next refresh; a refresh in which nothing changed does not decrypt the items again.
# touches: internal/source/passbolt/passbolt.go internal/source/source.go
# expects: a refresh in which no item changed decrypts none of them again (internal/source/passbolt/passbolt.go: fetch) -> Nothing changed
# expects: a refresh that has to log in again decrypts no unchanged item (internal/source/passbolt/passbolt.go: Fetch, internal/source/passbolt/passbolt.go: fetch) -> Log in again
# expects: a new name alone shows after the next refresh, for a v4 and a v5 item (internal/source/passbolt/passbolt.go: fetch, internal/source/passbolt/passbolt.go: read) -> Edit one field each
# expects: a new URI alone shows after the next refresh, for a v4 and a v5 item (internal/source/passbolt/passbolt.go: fetch, internal/source/passbolt/passbolt.go: read) -> Edit one field each
# expects: a new username alone is used after the next refresh, for a v4 and a v5 item (internal/source/passbolt/passbolt.go: fetch, internal/source/passbolt/passbolt.go: read) -> Edit one field each
# expects: a new password alone is used after the next refresh, for a v4 and a v5 item (internal/source/passbolt/passbolt.go: fetch, internal/source/passbolt/passbolt.go: read) -> Edit one field each
# expects: a new description alone is used after the next refresh, for a v4 and a v5 item (internal/source/passbolt/passbolt.go: fetch, internal/source/passbolt/passbolt.go: read) -> Edit one field each
# expects: an item whose resource type alone changed is read as its new type (internal/source/passbolt/passbolt.go: fetch, internal/source/passbolt/passbolt.go: read) -> Change the type
# expects: a deleted item is gone after the next refresh (internal/source/passbolt/passbolt.go: fetch) -> Delete an item
# expects: an item that cannot be read is reported again on every refresh (internal/source/passbolt/passbolt.go: fetch) -> Unreadable each refresh
# expects: an item that could not be read is read once its secret is repaired (internal/source/passbolt/passbolt.go: fetch) -> Repair the item

E=verify-entries-passbolt-changes-$(date +%s)@example.com
p=verify-entries-passbolt-changes
relay=passbolt-entries-passbolt-changes.example.com

cleanup() {
  stub break "$relay" || true
  stub forget "$relay" || true
  passbolt delete-user "$E" > /dev/null 2>&1 || true
  for v in v4 v5; do for f in username password; do stub forget "$p-$v-$f.example.com" || true; done; done
}
refreshed() { box root curl -sS -f --unix-socket /run/foblet/control.sock http://foblet/status | jq -r .Source.Refreshed; }
newer_than() { local now; now=$(refreshed) && [[ -n "$now" && "$now" != "$1" ]]; }
next_refresh() { local last; last=$(refreshed); wait_for 30 newer_than "$last"; }
refresh() { box root curl -sS -f -X POST --unix-socket /run/foblet/control.sock http://foblet/reload > /dev/null; }
cpu_ms() { box root systemctl show foblet -p CPUUsageNSec --value | awk '{ printf "%d", $1 / 1000000 }'; }
measure_refreshes() {
  local before
  next_refresh
  before=$(cpu_ms)
  for _ in 1 2 3; do next_refresh; done
  used=$((($(cpu_ms) - before) / 3))
}
listed() { box dev foblet list > "$EVIDENCE/list.txt"; grep -qxF "$1" "$EVIDENCE/list.txt"; }
sent_login() {
  box dev curl -sS -o /dev/null --unix-socket /run/foblet/api.sock -H 'Foblet-Login: basic' -H "Foblet-Address: https://$1" "http://$1/"
  stub requests "$1" | jq -r '.[-1].headers.Authorization[0]' | sed 's/^Basic //' | base64 -d
}
uses_login() { [[ "$(sent_login "$1")" == "$2" ]]; }
key_loaded() { box dev foblet status > "$EVIDENCE/status-keys.txt" || true; grep -q "$1  *loaded from passbolt, ssh-ed25519 $2" "$EVIDENCE/status-keys.txt"; }
create() {
  passbolt create "$E" "$(jq -n -c --arg type "$1" --arg name "$p-$1-$2" --arg username user --arg uri "https://$p-$1-$2.example.com" --arg password secret \
    --arg description "$3" '$ARGS.named')" > "$EVIDENCE/$1-$2.id"
}
edit() { passbolt update "$E" "$(cat "$EVIDENCE/$1.id")" "$2" > /dev/null; }

step "Connect" "An account with an RSA key holds a v4 and a v5 item for each field to edit, and foblet reads all ten."
box up > /dev/null
for n in 1 2; do box dev ssh-keygen -q -t ed25519 -N secret -f "/home/dev/key$n" -C "verify-$n"; done
key1=$(box dev cat /home/dev/key1) key2=$(box dev cat /home/dev/key2)
print1=$(box dev ssh-keygen -lf /home/dev/key1.pub | cut -d' ' -f2) print2=$(box dev ssh-keygen -lf /home/dev/key2.pub | cut -d' ' -f2)
passbolt user "$E" user rsa > /dev/null
jobs=()
for v in v4 v5; do
  for f in name uri username password; do create $v $f note & jobs+=($!); done
  create $v description "$key1" & jobs+=($!)
done
for job in "${jobs[@]}"; do wait "$job"; done
pb-connect "$E" --url "https://$relay" | grep -q 'it has 10 entries for this account'
printf 'user = "dev"\n\n[ssh]\nkeys = ["%s", "%s"]\n' "$p-v4-description" "$p-v5-description" | box root sh -c 'cat > /etc/foblet/foblet.toml'
box root foblet apply > /dev/null

step "Nothing changed" "Three refreshes in which nothing changed take the service under 40 ms of CPU each, where decrypting the ten items with their RSA key takes several times that."
measure_refreshes
echo "$used ms of CPU per refresh of 10 unchanged items, RSA-3072" | tee "$EVIDENCE/cpu.txt"
test "$used" -lt 40

step "Log in again" "While Passbolt says at every refresh that the session ended, each refresh logs in again, still without decrypting the ten items."
stub break "$relay" /auth/is-authenticated.json
stub forget "$relay"
measure_refreshes
stub break "$relay"
stub requests "$relay" | jq -r '.[] | "\(.method) \(.path)"' > "$EVIDENCE/requests-logging-in.txt"
test "$(grep -c '^POST /auth/login' "$EVIDENCE/requests-logging-in.txt")" -ge 3
echo "$used ms of CPU per refresh with a new login" | tee -a "$EVIDENCE/cpu.txt"
test "$used" -lt 200

step "Edit one field each" "One field of each item is edited, a different one per item; each new value is listed or used after the next refresh, for v4 and v5."
for v in v4 v5; do
  listed "passbolt  $p-$v-name  https://$p-$v-name.example.com"
  uses_login "$p-$v-username.example.com" user:secret
  uses_login "$p-$v-password.example.com" user:secret
  key_loaded "$p-$v-description" "$print1"
done
jobs=()
for v in v4 v5; do
  edit $v-name "{\"name\":\"$p-$v-renamed\"}" & jobs+=($!)
  edit $v-uri "{\"uri\":\"https://$p-$v-moved.example.com\"}" & jobs+=($!)
  edit $v-username '{"username":"user2"}' & jobs+=($!)
  edit $v-password '{"password":"secret2"}' & jobs+=($!)
  edit $v-description "$(jq -n -c --arg description "$key2" '$ARGS.named')" & jobs+=($!)
done
for job in "${jobs[@]}"; do wait "$job"; done
refresh
for v in v4 v5; do
  listed "passbolt  $p-$v-renamed  https://$p-$v-name.example.com"
  listed "passbolt  $p-$v-uri  https://$p-$v-moved.example.com"
  uses_login "$p-$v-username.example.com" user2:secret
  uses_login "$p-$v-password.example.com" user:secret2
  key_loaded "$p-$v-description" "$print2"
done
cp "$EVIDENCE/list.txt" "$EVIDENCE/list-edited.txt"
test "$(grep -c '^passbolt ' "$EVIDENCE/list-edited.txt")" -eq 10

step "Change the type" "The v4 item becomes a password-string item with its secret left as it was, so its password is now that whole secret text."
passbolt set-type "$E" "$(cat "$EVIDENCE/v4-password.id")" password-string > /dev/null
refresh
sent_login "$p-v4-password.example.com" > "$EVIDENCE/login-new-type.txt"
grep -q '^user:{.*"password":"secret2".*}$' "$EVIDENCE/login-new-type.txt"

step "Delete an item" "A deleted item is no longer listed or counted after the next refresh; the others stay."
passbolt delete "$E" "$(cat "$EVIDENCE/v5-uri.id")" > /dev/null
refresh
box dev foblet list > "$EVIDENCE/list-deleted.txt"
if grep -q "$p-v5-uri" "$EVIDENCE/list-deleted.txt"; then echo "the deleted item is still listed"; exit 1; fi
test "$(grep -c '^passbolt ' "$EVIDENCE/list-deleted.txt")" -eq 9

step "Unreadable each refresh" "An item with a damaged secret is left out, and each refresh reports it again."
passbolt create-raw "$E" "{\"name\":\"$p-damaged\",\"uri\":\"https://$p-damaged.example.com\",\"username\":\"u\",\"password\":\"x\",\"corrupt\":true}" > "$EVIDENCE/damaged.id"
reports() { box root journalctl -u foblet -o cat | grep -c "item $(cat "$EVIDENCE/damaged.id") is left out, it cannot be read"; }
reported_three_times() { [[ "$(reports)" -ge 3 ]]; }
wait_for 30 reported_three_times
box dev foblet status > "$EVIDENCE/status-damaged.txt" || true
grep -q 'could not be read and are left out: 1' "$EVIDENCE/status-damaged.txt"
if listed "passbolt  $p-damaged  https://$p-damaged.example.com"; then echo "the damaged item is listed"; exit 1; fi

step "Repair the item" "With a new secret, the item is listed and no longer counted as unreadable after the next refresh."
passbolt repair "$E" "$(cat "$EVIDENCE/damaged.id")" '{"password":"mended"}' > /dev/null
refresh
listed "passbolt  $p-damaged  https://$p-damaged.example.com"
box dev foblet status > "$EVIDENCE/status-mended.txt" || true
if grep -q 'could not be read' "$EVIDENCE/status-mended.txt"; then echo "foblet still counts an unreadable item"; exit 1; fi
