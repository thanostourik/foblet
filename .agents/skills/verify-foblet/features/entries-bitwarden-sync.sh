# foblet fetches the connected Bitwarden account's items at start and every refresh, keeps them while the server is away or the master password no longer unlocks, and drops them when the server refuses the account.
# touches: internal/source/bitwarden/bitwarden.go internal/source/source.go
# covers: foblet list, foblet status, api.sock request
# expects: foblet fetches all items at start and every refresh, keeps the last fetch while the server cannot be reached, drops it when the server refuses the API key or the account was deleted, and keeps it when the master password was changed, saying the saved one does not unlock the account (README.md:   foblet fetches all items when the service starts and again every minute. If the server cannot be reached, foblet keeps using what it fetched last. If it refuses the API key, for example because the key was rotated or the account was deleted, foblet drops what it fetched. If the master password was changed, foblet keeps what it fetched last, and `foblet status` says the saved master password does not unlock the account: run `foblet connect bitwarden` again.; internal/source/bitwarden/bitwarden.go: Fetch, internal/source/source.go: Refresh) -> Fetch at start, Fetch again, Unreachable keeps items, Master password changed keeps items, Deleted account drops items
# expects: a bot account sees new collection items at its next fetch, and removing it from the organization takes them away (README.md:   **Sharing with foblet.** Give foblet an account of its own, such as `foblet@example.com`, and make it a member of an organization with read-only access to one collection. Put the credentials foblet should use in that collection. foblet sees new items at its next fetch, and removing the account from the organization takes them away.; internal/source/bitwarden/bitwarden.go: read) -> Fetch again, Removed from the organization
# expects: a value changed in Bitwarden is used after the next fetch, with no restart (internal/source/bitwarden/bitwarden.go: sync, internal/source/bitwarden/bitwarden.go: readItem) -> Changed value
# expects: an item moved to the trash is dropped at the next fetch (internal/source/bitwarden/bitwarden.go: read) -> Trash drops item
# expects: an access token the server no longer takes is replaced by a new login, and the fetch goes on (internal/source/bitwarden/bitwarden.go: Fetch, internal/source/bitwarden/bitwarden.go: unauthorized) -> Master password changed keeps items
# expects: a sync refused right after a new login is a refusal (internal/source/bitwarden/bitwarden.go: Fetch, internal/source/bitwarden/bitwarden.go: logIn) -> Deleted account drops items
# expects: before the first fetch has worked, foblet tries again after the short retry during its first minute (internal/source/source.go: Run) -> Retry before first fetch
# expects: a refused login is tried again only at the next refresh, even before the first fetch has worked, so foblet does not hammer the login (internal/source/source.go: Run) -> Refused login waits

t=$(date +%s)
owner=verify-entries-bitwarden-sync-1-$t@example.com
bot=verify-entries-bitwarden-sync-2-$t@example.com
org=verify-entries-bitwarden-sync
p=verify-entries-bitwarden-sync
shared_host=$p-shared.example.com
url=https://vault.example.com

cleanup() {
  vaultwarden delete-user "$bot" > /dev/null 2>&1 || true
  vaultwarden delete-user "$owner" > /dev/null 2>&1 || true
  stub forget "$shared_host" || true
}
listing() { box dev foblet list; }
has_item() { listing | grep -q "^bitwarden $1"; }
login() { jq -n -c --arg name "$1" --arg password "$2" --arg uri "$3" --arg org "$4" '{type: "login", name: $name, username: "u", password: $password, uris: [$uri]} + (if $org == "" then {} else {org: $org} end)'; }
b64() { printf '%s' "$1" | base64 -w0; }
sent() { stub requests "$1" | jq -r '.[-1].headers.Authorization[0]'; }
proxy_up() {
  box root sh -c "setsid perl /root/vw-proxy.pl $vwip > /dev/null 2>&1 < /dev/null &"
  wait_for 10 box root bash -c 'exec 3<>/dev/tcp/127.0.0.1/443'
}
proxy_down() { box root sh -c 'kill -- -$(cat /root/vw-proxy.pid)'; }

cat > "$EVIDENCE/vw-proxy.pl" <<'PERL'
use strict; use IO::Socket::INET; use IO::Select;
my $host = shift; $SIG{CHLD} = 'IGNORE';
open my $f, '>', '/root/vw-proxy.pid' or die; print $f $$; close $f;
my $srv = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => 443, Listen => 20, ReuseAddr => 1) or die "listen: $!";
while (my $c = $srv->accept) {
  next if fork;
  my $u = IO::Socket::INET->new(PeerAddr => $host, PeerPort => 443) or exit;
  my $s = IO::Select->new($c, $u);
  while (my @r = $s->can_read) {
    for my $h (@r) {
      my $n = sysread($h, my $b, 65536);
      exit unless $n;
      syswrite($h == $c ? $u : $c, $b);
    }
  }
  exit;
}
PERL

step "Connect through a relay" "A bot account with its own login and read-only access to a collection with one login connects, through a relay in the box that the recipe can stop to make Vaultwarden unreachable."
box up > /dev/null
vaultwarden user "$owner" > /dev/null
vaultwarden user "$bot" > /dev/null
vaultwarden org "$owner" "$org" "$org-collection"
vaultwarden member "$owner" "$org" "$bot" read-only
vaultwarden create "$bot" "$(login "$p-own" own-secret "https://$p-own.example.com" "")" > /dev/null
shared=$(vaultwarden create "$owner" "$(login "$p-shared" shared-secret-1 "https://$shared_host" "$org")")
vwip=$(box root getent hosts vault.example.com | cut -d' ' -f1)
test -n "$vwip"
box put "$EVIDENCE/vw-proxy.pl" /root/vw-proxy.pl
box root sh -c "echo '127.0.0.1 vault.example.com' >> /etc/hosts"
proxy_up
bw-connect "$bot" | grep -q 'it has 2 entries for this account'

step "Fetch at start" "After the service restarts, a list right away holds both items, because the lookup waits for the first answer."
box root systemctl restart foblet
wait_for 30 sh -c "box dev foblet list > '$EVIDENCE/list-start.txt'; grep -q '^bitwarden $p-shared' '$EVIDENCE/list-start.txt'"
grep -q "^bitwarden $p-own" "$EVIDENCE/list-start.txt"

step "Fetch again" "A login the owner adds to the collection shows in the bot's list with no restart."
added=$(vaultwarden create "$owner" "$(login "$p-added" added-secret "https://$p-added.example.com" "$org")")
wait_for 20 sh -c "box dev foblet list | grep -q '^bitwarden $p-added'"

step "Changed value" "The owner renames the shared login and changes its password: the list shows the new name, and a request for its address is sent with the new password."
vaultwarden update "$owner" "$shared" "$(login "$p-renamed" shared-secret-2 "https://$shared_host" "$org")" > /dev/null
wait_for 20 sh -c "box dev foblet list | grep -q '^bitwarden $p-renamed'"
if has_item "$p-shared"; then echo "the old name is still listed"; exit 1; fi
code=$(box dev curl -sS -o /dev/null -w '%{http_code}' --unix-socket /run/foblet/api.sock -H 'Foblet-Login: basic' -H "Foblet-Address: https://$shared_host" "http://$shared_host/")
test "$code" = 200
test "$(sent "$shared_host")" = "Basic $(b64 u:shared-secret-2)"

step "Trash drops item" "A collection login the owner moves to the trash is gone from the list at the next fetch, and the others stay."
vaultwarden trash "$owner" "$added"
wait_for 20 sh -c "! box dev foblet list | grep -q '$p-added'"
has_item "$p-renamed"
has_item "$p-own"

step "Unreachable keeps items" "With the relay stopped, status reports that the fetch from Bitwarden failed and the list still holds both items."
proxy_down
wait_for 20 sh -c "box dev foblet status > '$EVIDENCE/status-down.txt'; grep -q 'PROBLEM: the last fetch failed: fetching from Bitwarden at $url failed' '$EVIDENCE/status-down.txt'"
listing > "$EVIDENCE/list-down.txt"
grep -q "^bitwarden $p-renamed" "$EVIDENCE/list-down.txt"
grep -q "^bitwarden $p-own" "$EVIDENCE/list-down.txt"

step "Retry before first fetch" "With Vaultwarden still unreachable, a restarted service has no Bitwarden items and says the login failed; when the relay returns, the items show within the short retry."
box root systemctl restart foblet
wait_for 30 sh -c "box dev foblet status > '$EVIDENCE/status-never.txt'; grep -q 'PROBLEM: Bitwarden login at $url failed' '$EVIDENCE/status-never.txt'"
if listing | grep -q '^bitwarden '; then echo "the list holds items that were never fetched"; exit 1; fi
proxy_up
wait_for 15 sh -c "box dev foblet list | grep -q '^bitwarden $p-renamed'"
has_item "$p-own"

step "Removed from the organization" "After the owner removes the bot from the organization, the collection's login is gone at the next fetch and the bot's own login stays."
vaultwarden remove-member "$owner" "$org" "$bot"
wait_for 20 sh -c "! box dev foblet list | grep -q '$p-renamed'"
has_item "$p-own"
box dev foblet status > "$EVIDENCE/status-removed.txt"
grep -q "^bitwarden  $url, 1 entry, fetched" "$EVIDENCE/status-removed.txt"

step "Master password changed keeps items" "After the bot's master password is changed in Vaultwarden, which ends its access token, foblet logs in again but cannot unlock: status says the saved master password does not unlock the account, and the list keeps the bot's login."
vaultwarden change-password "$bot"
wait_for 20 sh -c "box dev foblet status > '$EVIDENCE/status-password.txt'; grep -q 'PROBLEM: the last fetch failed: the saved master password does not unlock the Bitwarden account at $url' '$EVIDENCE/status-password.txt'"
has_item "$p-own"
box root journalctl -u foblet -o cat > "$EVIDENCE/journal-password.txt"

step "Deleted account drops items" "After the bot account is deleted, its token is refused and so is a new login: status says the login failed and the list has no Bitwarden items."
vaultwarden delete-user "$bot"
wait_for 20 sh -c "box dev foblet status > '$EVIDENCE/status-deleted.txt'; grep -q 'Bitwarden login at $url failed: the server answered 400' '$EVIDENCE/status-deleted.txt'"
if listing | grep -q '^bitwarden '; then echo "the list still holds Bitwarden items"; exit 1; fi
grep -q "^bitwarden  $url, 0 entries" "$EVIDENCE/status-deleted.txt"

step "Refused login waits" "A service restarted after the account was deleted, so with no fetch that worked, logs in again only at the next refresh (3 s in this build), not at the 1 s retry: Vaultwarden sees at most 5 refused logins from the box in 7 s, where the retry makes 8 or more."
ip=$(docker inspect -f "{{(index .NetworkSettings.Networks \"$VERIFY_NETWORK\").IPAddress}}" "$(box name)")
since=$(date -u +%Y-%m-%dT%H:%M:%SZ)
box root systemctl restart foblet
until=$(( $(date +%s) + 7 ))
wait_for 15 sh -c "test \$(date +%s) -ge $until"
docker logs --since "$since" "$VERIFY_VAULTWARDEN" 2>&1 | grep -F "Invalid client_id. IP: $ip." > "$EVIDENCE/refused-logins.txt" || true
refused=$(wc -l < "$EVIDENCE/refused-logins.txt")
test "$refused" -ge 1
test "$refused" -le 5
