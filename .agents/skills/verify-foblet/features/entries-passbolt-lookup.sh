# Look up a Passbolt item by address or name, in older and newer item types, with the store first and Passbolt after rm.
# touches: internal/entry/entry.go internal/passbolt/passbolt.go
# covers: api.sock request, foblet list, foblet status, foblet set, foblet rm, foblet module add, control GET /list
# expects: rm of a store entry leaves Passbolt's entry for the same address or name as the one used from then on (README.md:   Removes an entry from the store. If Passbolt has an entry for the same address or name, that one is used from then on.) -> Passbolt after rm
# expects: foblet reads every item the connected account can see, of both item types (README.md: ## How entries map to Passbolt items; README.md:   foblet reads every item the connected account can see, of Passbolt's older and newer item types.) -> List items, Match by slash
# expects: list shows each Passbolt item as passbolt, its name and its URIs (internal/passbolt/passbolt.go: List) -> List items
# expects: an address is matched to the item that has it as its URI, whatever the case (README.md:   | foblet asks for | Passbolt item that matches |; README.md:   | --- | --- |; README.md:   | an address, such as `https://jira.example.com` | the item that has this address as its URI. Upper and lower case and a slash at the end do not matter. |; internal/passbolt/passbolt.go: matches, internal/entry/entry.go: Normalize) -> Match by case
# expects: an address is matched to the item that has it as its URI, whatever the slash at the end (README.md:   | an address, such as `https://jira.example.com` | the item that has this address as its URI. Upper and lower case and a slash at the end do not matter. |; internal/passbolt/passbolt.go: matches, internal/entry/entry.go: Normalize) -> Match by slash
# expects: a name is matched to the item with this name, whatever the case (README.md:   | a name, such as `ssh-key` | the item with this name. Upper and lower case do not matter. |; internal/passbolt/passbolt.go: matches) -> Match by name
# expects: a key with :// is an address and matches only URIs, never an item's name (internal/entry/entry.go: IsAddress, internal/passbolt/passbolt.go: matches) -> Address is not a name
# expects: a key that no item matches finds nothing (internal/passbolt/passbolt.go: Find) -> Match nothing
# expects: if two items match the same address, foblet uses neither and status says so, and foblet set of the entry makes it used (README.md:   If two items match the same address or name, foblet uses neither and `foblet status` says so. Keep one, or save the one to use with `foblet set`. An item that foblet cannot read is left out, and `foblet status` counts it.; internal/passbolt/passbolt.go: Find) -> Two items match
# expects: when Passbolt refuses the account at boot, a lookup answers that error (internal/passbolt/passbolt.go: Find) -> Passbolt refuses at boot

email=verify-entries-passbolt-lookup-$(date +%s)@example.com
h=verify-entries-passbolt-lookup
hosts=("$h-a.example.com" "$h-b.example.com" "$h-d.example.com" "$h-dd.example.com" "$h-f.example.com" "$h-g.example.com" "$h-name.example.com" "$h-none.example.com" "$h-dup.example.com")

cleanup() {
  passbolt delete-user "$email" > /dev/null 2>&1 || true
  for host in "${hosts[@]}"; do stub forget "$host" || true; done
}

b64() { printf '%s' "$1" | base64 -w0; }
sent() { stub requests "$1" | jq -r '.[-1].headers.Authorization[0]'; }
count() { stub requests "$1" | jq length; }
item() { jq -n -c --arg type "$1" --arg name "$2" --arg username "$3" --arg uri "$4" --arg password "$5" --arg description "" '$ARGS.named'; }
# call <address> <host>: a request through the service socket with the basic login of <address>; prints the HTTP code
call() {
  local out
  out=$(box dev curl -sS -w '\n%{http_code}' --unix-socket /run/foblet/api.sock -H "Foblet-Login: basic" -H "Foblet-Address: $1" "http://$2/")
  printf '%s' "${out%$'\n'*}" > "$EVIDENCE/call-body.txt"
  printf '%s' "${out##*$'\n'}"
}

step "Make items" "A Passbolt account holds items of the older and newer types, and foblet connects to it."
box up > /dev/null
passbolt user "$email" > /dev/null
passbolt create "$email" "$(item v5 "$h-a-item" ua "https://Verify-Entries-Passbolt-Lookup-A.example.com" pa)" > /dev/null
passbolt create "$email" "$(item v4 "$h-b-item" ub "https://$h-b.example.com/" pb)" > /dev/null
passbolt create "$email" "$(item v5 "Verify-Entries-Passbolt-Lookup-Name" uc "" pc)" > /dev/null
passbolt create "$email" "$(item v5 "https://$h-d.example.com" ud "https://$h-dd.example.com" pd)" > /dev/null
passbolt create "$email" "$(item v5 "$h-f-one" uf1 "https://$h-f.example.com" pf1)" > /dev/null
passbolt create "$email" "$(item v4 "$h-f-two" uf2 "https://$h-f.example.com/" pf2)" > /dev/null
passbolt create "$email" "$(item v5 "$h-g-item" ug "https://$h-g.example.com" pg)" > /dev/null
pb-connect "$email" | tee "$EVIDENCE/connect.txt"
grep -q 'it has 7 entries for this account' "$EVIDENCE/connect.txt"

step "List items" "foblet list prints each Passbolt item, of both types, with its name and URIs."
box dev foblet list | tee "$EVIDENCE/list.txt"
grep -q -x "passbolt  $h-a-item  https://Verify-Entries-Passbolt-Lookup-A.example.com" "$EVIDENCE/list.txt"
grep -q -x "passbolt  $h-b-item  https://$h-b.example.com/" "$EVIDENCE/list.txt"
grep -q -x "passbolt  Verify-Entries-Passbolt-Lookup-Name" "$EVIDENCE/list.txt"
grep -q -x "passbolt  https://$h-d.example.com  https://$h-dd.example.com" "$EVIDENCE/list.txt"

step "Match by case" "An address in lower case finds the item whose URI has upper case, and the request is sent with that item's login."
test "$(call "https://$h-a.example.com" "$h-a.example.com")" = 200
test "$(sent "$h-a.example.com")" = "Basic $(b64 ua:pa)"
test "$(call "https://$(echo "$h-a" | tr a-z A-Z).example.com" "$h-a.example.com")" = 200

step "Match by slash" "An address without the slash finds the older-type item whose URI ends in a slash."
test "$(call "https://$h-b.example.com" "$h-b.example.com")" = 200
test "$(sent "$h-b.example.com")" = "Basic $(b64 ub:pb)"
test "$(call "https://$h-b.example.com/" "$h-b.example.com")" = 200

step "Match by name" "A module whose front login is a name in lower case finds the item whose name has upper case."
printf '[front]\nhosts = ["%s"]\nlogin = "%s"\ntype = "basic"\n' "$h-name.example.com" "$h-name" | box root sh -c "cat > /root/$h-name.toml"
box root foblet module add "/root/$h-name.toml"
box dev foblet status > "$EVIDENCE/status-name.txt" || true
grep -q "login entry $h-name: loaded from passbolt" "$EVIDENCE/status-name.txt"
code=$(box dev curl -sS -o /dev/null -w '%{http_code}' --unix-socket /run/foblet/api.sock "http://$h-name.example.com/")
test "$code" = 200
test "$(sent "$h-name.example.com")" = "Basic $(b64 uc:pc)"

step "Address is not a name" "An address that is only the name of an item finds nothing, while the item's own URI finds it."
before=$(count "$h-d.example.com")
if [[ "$(call "https://$h-d.example.com" "$h-d.example.com")" == 200 ]]; then echo "the item was found by its name"; exit 1; fi
test "$(count "$h-d.example.com")" -eq "$before"
test "$(call "https://$h-dd.example.com" "$h-dd.example.com")" = 200
test "$(sent "$h-dd.example.com")" = "Basic $(b64 ud:pd)"

step "Match nothing" "An address no item has is refused and nothing is sent."
code=$(call "https://$h-none.example.com" "$h-none.example.com")
if [[ "$code" == 200 ]]; then exit 1; fi
grep -q 'no entry for' "$EVIDENCE/call-body.txt"
test "$(count "$h-none.example.com")" -eq 0

step "Two items match" "Two items for one address make status report it and the request refused; foblet set of that address makes it used."
printf '[front]\nhosts = ["%s"]\nlogin = "https://%s"\ntype = "basic"\n' "$h-dup.example.com" "$h-f.example.com" | box root sh -c "cat > /root/$h-dup.toml"
box root foblet module add "/root/$h-dup.toml"
box dev foblet status > "$EVIDENCE/status-two.txt" || true
grep -q "Passbolt has 2 items for \"https://$h-f.example.com\": keep one, or save the one to use with \"foblet set\"" "$EVIDENCE/status-two.txt"
code=$(call "https://$h-f.example.com" "$h-f.example.com")
if [[ "$code" == 200 ]]; then exit 1; fi
grep -q 'Passbolt has 2 items' "$EVIDENCE/call-body.txt"
test "$(count "$h-f.example.com")" -eq 0
printf 'verify-lookup-store-secret\n' | box root foblet set "https://$h-f.example.com" --username verify-lookup-store-user --secret-file - > /dev/null
test "$(call "https://$h-f.example.com" "$h-f.example.com")" = 200
test "$(sent "$h-f.example.com")" = "Basic $(b64 verify-lookup-store-user:verify-lookup-store-secret)"

step "Passbolt after rm" "A store entry for an address Passbolt has is used first; after foblet rm, the Passbolt item is used."
printf 'verify-lookup-store-secret-g\n' | box root foblet set "https://$h-g.example.com" --username verify-lookup-store-user-g --secret-file - > /dev/null
test "$(call "https://$h-g.example.com" "$h-g.example.com")" = 200
test "$(sent "$h-g.example.com")" = "Basic $(b64 verify-lookup-store-user-g:verify-lookup-store-secret-g)"
box root foblet rm "https://$h-g.example.com" > /dev/null
test "$(call "https://$h-g.example.com" "$h-g.example.com")" = 200
test "$(sent "$h-g.example.com")" = "Basic $(b64 ug:pg)"

step "Passbolt refuses at boot" "After the account is deleted and the service restarts, a lookup of a Passbolt-only address answers Passbolt's refusal."
passbolt delete-user "$email" > /dev/null
box root systemctl restart foblet
box dev foblet status > "$EVIDENCE/status-refused.txt" || true
code=$(call "https://$h-a.example.com" "$h-a.example.com")
if [[ "$code" == 200 ]]; then exit 1; fi
grep -q 'Passbolt login at https://passbolt.example.com' "$EVIDENCE/call-body.txt"
