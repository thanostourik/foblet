# Read what the running service has loaded with foblet status and foblet list, as the configured user or root, and see others refused.
# touches: internal/service/service.go
# covers: control GET /status, control GET /list
# expects: list and status work for the configured user and for root (README.md:   `list` and `status` work for the configured user and for root.) -> Read as dev and root
# expects: status reports the configured user, the store's entry count and that no source is connected (internal/service/service.go: GET /status, internal/service/service.go: current) -> Read as dev and root
# expects: status shows each module with its login entry and where the entry is loaded from (internal/service/service.go: GET /status, internal/service/service.go: lookup) -> Read as dev and root
# expects: status shows a module's login entry error when the entry is missing and no password manager is connected (internal/service/service.go: GET /status, internal/service/service.go: lookup) -> Read as dev and root
# expects: list shows the store's entries as from the store (internal/service/service.go: GET /list) -> Read as dev and root, List as JSON
# expects: control refuses a user who is neither root nor the configured user with 403 (internal/service/service.go: allow, internal/service/service.go: control) -> Refuse other user
# expects: status shows Passbolt's address and entry count once connected (internal/service/service.go: GET /status) -> Connect Passbolt
# expects: a module's login entry is found in Passbolt when the store has none (internal/service/service.go: lookup) -> Connect Passbolt
# expects: a module's login entry that neither the store nor Passbolt has is an error naming both (internal/service/service.go: lookup, internal/service/service.go: GET /status) -> Connect Passbolt
# expects: list shows Passbolt's items after the store's, with their addresses (internal/service/service.go: GET /list) -> Connect Passbolt
# expects: status reports an error of the store beside the entries it counts (internal/service/service.go: GET /status) -> Unreadable store
# expects: an error reading the store answers list with 500 and the error (internal/service/service.go: GET /list, internal/service/service.go: allow) -> Unreadable store

p=verify-service-control
mail=$p-1@example.com
dir=/var/lib/foblet/entries

cleanup() { passbolt delete-user "$mail" || true; box rm || true; }

body() { printf '[front]\nhosts = ["%s"]\nlogin = "%s"\ntype = "basic"\n' "$1" "$2"; }
control() { local out; out=$(box "$1" curl -sS -w '\n%{http_code}' --unix-socket /run/foblet/control.sock "http://foblet/$3"); printf '%s\n' "${out%$'\n'*}" > "$EVIDENCE/$2"; printf '%s' "${out##*$'\n'}"; }

step "Start box" "A fresh box boots; two store entries and three modules are made: one whose login entry is in the store, one whose entry is nowhere, one whose entry is in Passbolt."
box up > /dev/null
printf '%s\n' "$p-secret" | box root foblet set "https://$p-gate.example.com" --username "$p-user" --secret-file - > /dev/null
printf '%s\n' "$p-secret" | box root foblet set "$p-key" --secret-file - > /dev/null
body front-sc-a.example.com "https://$p-gate.example.com" | box put /dev/stdin "/root/$p-a.toml"
body front-sc-b.example.com "https://$p-missing.example.com" | box put /dev/stdin "/root/$p-b.toml"
body front-sc-c.example.com "https://$p-pb.example.com" | box put /dev/stdin "/root/$p-c.toml"
for m in a b c; do box root foblet module add "/root/$p-$m.toml"; done

step "Read as dev and root" "foblet status and foblet list work for dev and for root, and print the user, two store entries, no source connected, and each module with where its login entry is from."
for who in dev root; do
  box "$who" foblet status > "$EVIDENCE/status-$who.txt" || true
  grep -q -x 'user       dev' "$EVIDENCE/status-$who.txt"
  grep -q -x 'store      2 entries' "$EVIDENCE/status-$who.txt"
  grep -q -x 'source     not connected' "$EVIDENCE/status-$who.txt"
  grep -q -F "login entry https://$p-gate.example.com: loaded from store" "$EVIDENCE/status-$who.txt"
  grep -q -F "front login for front-sc-b.example.com" "$EVIDENCE/status-$who.txt"
  grep -q -F "no entry for \"https://$p-missing.example.com\" in the store, and no password manager is connected" "$EVIDENCE/status-$who.txt"
  box "$who" foblet list > "$EVIDENCE/list-$who.txt"
  grep -q -x "store     https://$p-gate.example.com" "$EVIDENCE/list-$who.txt"
  grep -q -x "store     $p-key" "$EVIDENCE/list-$who.txt"
done

step "List as JSON" "GET /list on the control socket, as dev, answers 200 with both store entries as from store, and no Passbolt item."
test "$(control dev list.json list)" = 200
jq -e --arg a "https://$p-gate.example.com" --arg k "$p-key" 'length == 2 and all(.[]; .From == "store") and any(.[]; .Name == $a) and any(.[]; .Name == $k)' "$EVIDENCE/list.json" > /dev/null

step "Refuse other user" "The user other, who is neither root nor dev, is refused by status and list: 403 on the control socket and an error with exit 1 from the commands."
test "$(control other status-other.txt status)" = 403
test "$(control other list-other.txt list)" = 403
grep -q -F 'only root and the user "dev" may ask foblet about its entries' "$EVIDENCE/status-other.txt"
if box other foblet status > "$EVIDENCE/cli-status-other.txt" 2>&1; then exit 1; fi
if box other foblet list > "$EVIDENCE/cli-list-other.txt" 2>&1; then exit 1; fi
grep -q -F 'only root and the user "dev" may ask foblet about its entries' "$EVIDENCE/cli-status-other.txt"
grep -q -F 'only root and the user "dev" may ask foblet about its entries' "$EVIDENCE/cli-list-other.txt"

step "Connect Passbolt" "With a Passbolt account holding the login entry's item, status shows Passbolt's address and entry count, the module's entry is loaded from Passbolt, the missing entry's error names the store and Passbolt, and list shows the item."
passbolt user "$mail" > /dev/null
passbolt create "$mail" "{\"type\":\"v4\",\"name\":\"$p-item\",\"username\":\"$p-pbuser\",\"uri\":\"https://$p-pb.example.com\",\"password\":\"$p-pbpass\"}" > "$EVIDENCE/created.txt"
pb-connect "$mail" > "$EVIDENCE/connect.txt"
wait_for 20 bash -c "box dev foblet status > '$EVIDENCE/status-pb.txt' || true; grep -q -F 'login entry https://$p-pb.example.com: loaded from passbolt' '$EVIDENCE/status-pb.txt'"
grep -q -E '^passbolt   https://passbolt.example.com, 1 entry, fetched' "$EVIDENCE/status-pb.txt"
grep -q -F "no entry for \"https://$p-missing.example.com\" in the store or in Passbolt" "$EVIDENCE/status-pb.txt"
grep -q -F "login entry https://$p-gate.example.com: loaded from store" "$EVIDENCE/status-pb.txt"
test "$(control dev list-pb.json list)" = 200
jq -e --arg n "$p-item" --arg u "https://$p-pb.example.com" 'length == 3 and .[2].From == "passbolt" and .[2].Name == $n and (.[2].URIs | index($u)) != null and ([.[0], .[1]] | all(.From == "store"))' "$EVIDENCE/list-pb.json" > /dev/null
box dev foblet list | grep -q -E "^passbolt  +$p-item"

step "Unreadable store" "With the store folder made unreadable to the service, status still answers and shows a store error, and list answers 500 with the error; the folder is then restored."
mode=$(box root stat -c %a "$dir")
box root chmod 000 "$dir"
test "$(control dev status-bad.json status)" = 200
jq -e '.StoreError | test("permission denied")' "$EVIDENCE/status-bad.json" > /dev/null
box dev foblet status > "$EVIDENCE/status-bad.txt" || true
grep -q -E '^store      PROBLEM: .*permission denied' "$EVIDENCE/status-bad.txt"
test "$(control dev list-bad.txt list)" = 500
grep -q 'permission denied' "$EVIDENCE/list-bad.txt"
box root chmod "$mode" "$dir"
test "$(control dev list-ok.json list)" = 200
