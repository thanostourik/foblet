# foblet fetches the connected Passbolt account's items at start and every refresh, keeps them when Passbolt is unreachable, and drops them when Passbolt refuses the account.
# touches: internal/source/source.go internal/source/passbolt/passbolt.go
# expects: foblet fetches all items when the service starts (README.md:   foblet fetches all items when the service starts and again every minute. A value changed in Passbolt is used within a minute, with no restart. If Passbolt cannot be reached, foblet keeps using what it fetched last. If Passbolt answers and refuses the account, for example because the account was deleted, foblet drops what it fetched.; internal/source/source.go: Run, internal/source/source.go: Refresh, internal/source/passbolt/passbolt.go: fetch) -> Fetch at start
# expects: foblet fetches again every refresh, so an item made in Passbolt shows with no restart (README.md:   foblet fetches all items when the service starts and again every minute. A value changed in Passbolt is used within a minute, with no restart. If Passbolt cannot be reached, foblet keeps using what it fetched last. If Passbolt answers and refuses the account, for example because the account was deleted, foblet drops what it fetched.; internal/source/source.go: Run, internal/source/source.go: Refresh) -> Fetch again
# expects: a value changed in Passbolt is used within a refresh, with no restart (README.md:   foblet fetches all items when the service starts and again every minute. A value changed in Passbolt is used within a minute, with no restart. If Passbolt cannot be reached, foblet keeps using what it fetched last. If Passbolt answers and refuses the account, for example because the account was deleted, foblet drops what it fetched.; internal/source/source.go: Refresh, internal/source/passbolt/passbolt.go: fetch) -> Changed value
# expects: when Passbolt cannot be reached, foblet keeps using what it fetched last and says what failed (README.md:   foblet fetches all items when the service starts and again every minute. A value changed in Passbolt is used within a minute, with no restart. If Passbolt cannot be reached, foblet keeps using what it fetched last. If Passbolt answers and refuses the account, for example because the account was deleted, foblet drops what it fetched.; internal/source/source.go: Refresh, internal/source/passbolt/passbolt.go: fetch) -> Unreachable keeps items
# expects: when Passbolt answers and refuses the account, foblet drops what it fetched (README.md:   foblet fetches all items when the service starts and again every minute. A value changed in Passbolt is used within a minute, with no restart. If Passbolt cannot be reached, foblet keeps using what it fetched last. If Passbolt answers and refuses the account, for example because the account was deleted, foblet drops what it fetched.; internal/source/source.go: Refresh, internal/source/passbolt/passbolt.go: fetch, internal/source/passbolt/passbolt.go: answered) -> Refused drops items
# expects: before its first fetch has worked, foblet tries again after a short retry during its first minute instead of waiting a whole refresh (internal/source/source.go: Run) -> Retry before first fetch
# expects: a lookup right after the service starts waits for Passbolt's first answer, and does not wait on when that answer is a failure (internal/source/source.go: WaitFirstAttempt, internal/source/source.go: Attempted) -> Fetch at start, Retry before first fetch
# expects: a saved key or passphrase that cannot be used is reported, not retried as a refusal (internal/source/passbolt/passbolt.go: fetch) -> Unusable key
# expects: a refresh that starts while another one runs waits for it, so two runs never overlap, those of reloads and of the regular refresh alike (internal/source/source.go: Refresh) -> Refreshes never overlap
# expects: an item whose secret cannot be read is left out and counted (internal/source/passbolt/passbolt.go: fetch) -> Unreadable item

E=verify-entries-passbolt-sync-1@example.com
accounts=$VERIFY_RUN_DIR/data/passbolt
p=verify-entries-passbolt-sync

cleanup() { passbolt delete-user "$E" || true; BOX=refresh box rm || true; }
listing() { box dev foblet list; }
has_item() { listing | grep -q "passbolt  $1"; }
proxy_up() {
  box root sh -c "setsid perl /root/pb-proxy.pl $pbip > /dev/null 2>&1 < /dev/null &"
  wait_for 10 box root bash -c 'exec 3<>/dev/tcp/127.0.0.1/443'
}
proxy_down() { box root sh -c 'kill -- -$(cat /root/pb-proxy.pid)'; }

cat > "$EVIDENCE/pb-proxy.pl" <<'PERL'
use strict; use IO::Socket::INET; use IO::Select;
my $host = shift; $SIG{CHLD} = 'IGNORE';
open my $f, '>', '/root/pb-proxy.pid' or die; print $f $$; close $f;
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

step "Connect through a relay" "A box connects to a Passbolt account with one item, through a relay in the box that the recipe can stop to make Passbolt unreachable."
box up > /dev/null
passbolt delete-user "$E" > /dev/null 2>&1 || true
rm -f "$accounts/$E.key" "$accounts/$E.pass"
passbolt user "$E" > /dev/null
passbolt create "$E" "{\"type\":\"v4\",\"name\":\"$p-first\",\"uri\":\"https://$p.example.com\",\"username\":\"u\",\"password\":\"p1\"}" > "$EVIDENCE/first-id.txt"
pbip=$(box root getent hosts passbolt.example.com | cut -d' ' -f1)
test -n "$pbip"
box put "$EVIDENCE/pb-proxy.pl" /root/pb-proxy.pl
box root sh -c "echo '127.0.0.1 passbolt.example.com' >> /etc/hosts"
proxy_up
pb-connect "$E" | grep -q 'it has 1 entry for this account'

step "Fetch at start" "After the service restarts, a list right away holds the account's item, because the lookup waits for Passbolt's first answer."
box root systemctl restart foblet
wait_for 30 sh -c "box dev foblet list > '$EVIDENCE/list-start.txt'; grep -q 'passbolt  $p-first' '$EVIDENCE/list-start.txt'"

step "Fetch again" "An item made in Passbolt after the service started shows in the list with no restart."
passbolt create "$E" "{\"type\":\"v5\",\"name\":\"$p-second\",\"uri\":\"https://$p-2.example.com\",\"username\":\"u\",\"password\":\"p2\"}" > /dev/null
wait_for 20 sh -c "box dev foblet list | grep -q 'passbolt  $p-second'"

step "Changed value" "An item renamed in Passbolt shows under its new name and no longer under the old one, with no restart."
id=$(jq -r --arg n "$p-first" '.[] | select(.name == $n) | .id' <<< "$(passbolt list "$E")")
test -n "$id"
passbolt update "$E" "$id" "{\"type\":\"v4\",\"name\":\"$p-renamed\",\"uri\":\"https://$p.example.com\",\"username\":\"u\",\"password\":\"p3\"}" > /dev/null
wait_for 20 sh -c "box dev foblet list | grep -q 'passbolt  $p-renamed'"
if has_item "$p-first"; then echo "the old name is still listed"; exit 1; fi
has_item "$p-second"

step "Unreachable keeps items" "With the relay stopped, Passbolt cannot be reached: foblet status reports the failure and the list still holds both items."
proxy_down
wait_for 20 sh -c "box dev foblet status > '$EVIDENCE/status-down.txt'; grep -q PROBLEM '$EVIDENCE/status-down.txt'"
if grep -q 'There is no user' "$EVIDENCE/status-down.txt"; then echo "Passbolt did not refuse"; exit 1; fi
listing > "$EVIDENCE/list-down.txt"
grep -q "passbolt  $p-renamed" "$EVIDENCE/list-down.txt"
grep -q "passbolt  $p-second" "$EVIDENCE/list-down.txt"

step "Retry before first fetch" "With Passbolt still unreachable, a restarted service has nothing from Passbolt; when the relay returns, the items show within the short retry."
box root systemctl restart foblet
wait_for 30 sh -c "box dev foblet status | grep -q PROBLEM"
listing > "$EVIDENCE/list-never.txt"
if grep -q '^passbolt ' "$EVIDENCE/list-never.txt"; then echo "the list holds Passbolt items that were never fetched"; exit 1; fi
proxy_up
wait_for 15 sh -c "box dev foblet list | grep -q 'passbolt  $p-renamed'"
has_item "$p-second"

step "Unreadable item" "An item whose encrypted secret is damaged (Passbolt accepts it, its own account cannot decrypt it) is left out of the list and counted: foblet status says 1 item could not be read, and the other items are still listed."
passbolt create-raw "$E" "{\"name\":\"$p-foreign\",\"uri\":\"https://$p-3.example.com\",\"username\":\"u\",\"password\":\"p4\",\"corrupt\":true}" > "$EVIDENCE/foreign-id.txt"
wait_for 20 sh -c "box dev foblet status > '$EVIDENCE/status-unreadable.txt'; grep -q 'could not be read and are left out: 1' '$EVIDENCE/status-unreadable.txt'"
listing > "$EVIDENCE/list-unreadable.txt"
if grep -q "$p-foreign" "$EVIDENCE/list-unreadable.txt"; then echo "the unreadable item is listed"; exit 1; fi
grep -q "passbolt  $p-renamed" "$EVIDENCE/list-unreadable.txt"
grep -q "passbolt  $p-second" "$EVIDENCE/list-unreadable.txt"
box root journalctl -u foblet -o cat > "$EVIDENCE/journal-unreadable.txt"
grep -q "item $(cat "$EVIDENCE/foreign-id.txt") is left out, it cannot be read: .*decrypt" "$EVIDENCE/journal-unreadable.txt"

step "Refused drops items" "When the account is deleted in Passbolt, Passbolt answers and refuses it: foblet status says so and the list has no Passbolt items."
passbolt delete-user "$E" > /dev/null
wait_for 30 sh -c "box dev foblet status > '$EVIDENCE/status-refused.txt'; grep -q 'There is no user associated with this key' '$EVIDENCE/status-refused.txt'"
listing > "$EVIDENCE/list-refused.txt"
if grep -q '^passbolt ' "$EVIDENCE/list-refused.txt"; then echo "the list still holds Passbolt items"; exit 1; fi

step "Unusable key" "A saved passphrase that does not open the key is reported as not usable after a restart."
box root sh -c 'jq ".passphrase = \"wrong\"" /var/lib/foblet/source.json > /root/source.json && cat /root/source.json > /var/lib/foblet/source.json'
box root systemctl restart foblet
wait_for 30 sh -c "box dev foblet status > '$EVIDENCE/status-key.txt'; grep -q 'is not usable' '$EVIDENCE/status-key.txt'"

step "Refreshes never overlap" "In a box of its own, two reloads sent at once while the program takes 1 s per run each make a run of their own, and no run of the program, from a reload or the regular refresh, starts before the previous one ended."
BOX=refresh box up > /dev/null
cat > "$EVIDENCE/slow-program" <<'SH'
#!/bin/bash
echo "run-start $$ $(date +%s%N)" >&2
timeout 1 tail -f /dev/null
echo "run-end $$ $(date +%s%N)" >&2
echo '{"items":[]}'
SH
BOX=refresh box root mkdir -p /usr/local/lib/foblet/sources
BOX=refresh box root chmod 755 /usr/local/lib/foblet /usr/local/lib/foblet/sources
BOX=refresh box put "$EVIDENCE/slow-program" /usr/local/lib/foblet/sources/slow
BOX=refresh box root chmod 755 /usr/local/lib/foblet/sources/slow
BOX=refresh box root foblet connect command --program /usr/local/lib/foblet/sources/slow 2> /dev/null | grep -q 'it has 0 entries for this account'
reload() { BOX=refresh box root curl -sS -f -X POST --unix-socket /run/foblet/control.sock http://foblet/reload; }
t0=$(BOX=refresh box root date +%s%N)
reload > "$EVIDENCE/reload-1.txt" 2>&1 &
first=$!
reload > "$EVIDENCE/reload-2.txt" 2>&1 &
second=$!
rc1=0; rc2=0
wait $first || rc1=$?
wait $second || rc2=$?
t1=$(BOX=refresh box root date +%s%N)
test "$rc1" -eq 0
test "$rc2" -eq 0
wait_for 20 sh -c "BOX=refresh box root journalctl -u foblet -o cat > '$EVIDENCE/journal-slow.txt'; test \$(grep -c '^command: run-end ' '$EVIDENCE/journal-slow.txt') -ge 4"
grep -E '^command: run-(start|end) ' "$EVIDENCE/journal-slow.txt" | awk '{print $4, $2, $3}' | sort -n > "$EVIDENCE/runs-slow.txt"
awk '$2 == "run-start" { if (open) { print "run started before the previous one ended: " $0; bad = 1 } open = 1; next }
     $2 == "run-end" { if (!open) { print "run ended without a start: " $0; bad = 1 } open = 0 }
     END { exit bad }' "$EVIDENCE/runs-slow.txt"
during=$(awk -v a="$t0" -v b="$t1" '$2 == "run-start" && $1 >= a && $1 <= b' "$EVIDENCE/runs-slow.txt" | wc -l)
echo "runs started during the two reloads: $during" >> "$EVIDENCE/runs-slow.txt"
test "$during" -ge 2
