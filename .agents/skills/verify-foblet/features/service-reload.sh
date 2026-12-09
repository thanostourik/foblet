# Make the running foblet service re-read its config and modules through the control socket, and start, stop and refuse to start.
# touches: internal/service/service.go
# covers: control POST /reload
# expects: the service starts, listens on its three sockets for anyone, and tells systemd it is ready (service.go: Run, service.go: listen, service.go: notifyReady) -> Start service
# expects: the control socket serves root and the configured user for status, and refuses everyone else (service.go: control, service.go: allow) -> Refuse callers
# expects: reload is for root only, and refuses the configured user (service.go: POST /reload, service.go: allow) -> Refuse callers
# expects: POST /reload re-reads the config file and starts the addresses it adds (service.go: POST /reload, service.go: reload) -> Reload config
# expects: POST /reload re-reads the module files (service.go: POST /reload, service.go: reload) -> Reload modules
# expects: reload keeps the address and the signer whose settings did not change (service.go: reload) -> Unchanged parts stay
# expects: reload stops an address the config no longer has, and an address whose settings changed (service.go: reload) -> Removed and changed addresses
# expects: reload with a config that has an error answers with that error and keeps what was running (service.go: POST /reload, service.go: reload) -> Reload broken config
# expects: reload of a connected Passbolt fetches again before it answers (service.go: POST /reload) -> Reload Passbolt
# expects: a stop by SIGTERM ends the service cleanly (service.go: Run) -> Stop service
# expects: the service refuses to start on a store of a format it cannot read, and says why (service.go: Run) -> Refuse to start
# expects: the service refuses to start on a config file with an error (service.go: Run, service.go: reload) -> Refuse to start
# expects: the service starts again over leftover sockets of the stopped one (service.go: listen) -> Start over old sockets
# expects: the service refuses to start when a socket's old file cannot be removed (service.go: listen, service.go: Run) -> Start over old sockets
# expects: reload of a Passbolt that has not answered yet waits for its first answer (service.go: POST /reload) -> Reload waits for first answer

email=verify-service-reload-1@example.com
key=verify-service-reload-key

cleanup() { passbolt delete-user "$email" > /dev/null 2>&1 || true; }

ctl() { local out=$1 who=$2; shift 2; box "$who" curl -s --unix-socket /run/foblet/control.sock -w '\n%{http_code}' "$@" > "$EVIDENCE/$out"; }
code() { tail -n 1 "$EVIDENCE/$1"; }
cfg() { box root sh -c 'cat > /etc/foblet/foblet.toml'; }
listening() { box root curl -s -o /dev/null --max-time 5 "http://127.0.0.1:$1/"; }
closed() { if box root curl -s -o /dev/null --max-time 5 "http://127.0.0.1:$1/"; then return 1; fi; }
status_has() { rc=0; box dev foblet status > "$EVIDENCE/wait-status.txt" 2>&1 || true; grep -q -F -e "$1" "$EVIDENCE/wait-status.txt"; }

step "Start service" "The service is active as a notify service, and its three sockets are open to everyone (mode 666)."
box up > /dev/null
test "$(box root systemctl show foblet -p Type --value)" = notify
test "$(box root systemctl show foblet -p ActiveState --value)" = active
for sock in ssh control api; do
  test "$(box root stat -c %a "/run/foblet/$sock.sock")" = 666
done

step "Refuse callers" "A reload by the configured user and a status by another user are both refused with 403 (the reload with a root-only message), and root's reload and the user's status work."
ctl reload-dev.txt dev -X POST http://foblet/reload
test "$(code reload-dev.txt)" = 403
grep -q -x 'only root may ask foblet to do this' "$EVIDENCE/reload-dev.txt"
ctl status-other.txt other http://foblet/status
test "$(code status-other.txt)" = 403
grep -q 'only root and the user "dev" may ask foblet about its entries' "$EVIDENCE/status-other.txt"
ctl status-dev.txt dev http://foblet/status
test "$(code status-dev.txt)" = 200
grep -q '"User":"dev"' "$EVIDENCE/status-dev.txt"
ctl status-root.txt root http://foblet/status
test "$(code status-root.txt)" = 200
ctl reload-root.txt root -X POST http://foblet/reload
test "$(code reload-root.txt)" = 200
grep -q -x '{}' "$EVIDENCE/reload-root.txt"

step "Reload config" "After the config file gets a key and an address, a reload by root answers 200 and the address listens, with no restart."
box root ssh-keygen -q -t ed25519 -N '' -f /root/verify-key
box root sh -c "foblet set $key --note-file - < /root/verify-key" > /dev/null
cfg <<EOF
user = "dev"

[ssh]
keys = ["$key"]

[address.one]
upstream = "https://git-one-service-reload.example.com"
port = 7416
login = "basic"
git = true
EOF
pid=$(box root systemctl show foblet -p MainPID --value)
ctl reload-config.txt root -X POST http://foblet/reload
test "$(code reload-config.txt)" = 200
wait_for 10 listening 7416
box dev foblet status > "$EVIDENCE/status-config.txt" || true
grep -q -F "$key loaded from store" "$EVIDENCE/status-config.txt"
grep -q -F "one          http://127.0.0.1:7416 -> https://git-one-service-reload.example.com (basic)" "$EVIDENCE/status-config.txt"
test "$(box root systemctl show foblet -p MainPID --value)" = "$pid"

step "Reload modules" "After a module file is put in the modules folder, a reload shows the module in status."
printf '[front]\nhosts = ["front-service-reload.example.com"]\nlogin = "https://front-service-reload.example.com/auth-gate"\ntype = "basic"\n' | box root sh -c 'mkdir -p /etc/foblet/modules && chmod 755 /etc/foblet/modules && cat > /etc/foblet/modules/verify-service-reload-front.toml && chmod 644 /etc/foblet/modules/verify-service-reload-front.toml'
ctl reload-module.txt root -X POST http://foblet/reload
test "$(code reload-module.txt)" = 200
box dev foblet status > "$EVIDENCE/status-module.txt" || true
grep -q -F "verify-service-reload-front front login for front-service-reload.example.com" "$EVIDENCE/status-module.txt"

step "Unchanged parts stay" "A reload that only adds a second address leaves the first address listening and the key loaded."
cfg <<EOF
user = "dev"

[ssh]
keys = ["$key"]

[address.one]
upstream = "https://git-one-service-reload.example.com"
port = 7416
login = "basic"
git = true

[address.two]
upstream = "https://git-two-service-reload.example.com"
port = 7417
login = "basic"
git = true
EOF
ctl reload-same.txt root -X POST http://foblet/reload
test "$(code reload-same.txt)" = 200
wait_for 10 listening 7417
listening 7416
box dev foblet status > "$EVIDENCE/status-same.txt" || true
grep -q -F "$key loaded from store" "$EVIDENCE/status-same.txt"

step "Removed and changed addresses" "After a reload that drops the second address and moves the first to another port, the dropped and the old ports refuse connections and the new port listens."
cfg <<EOF
user = "dev"

[ssh]
keys = ["$key"]

[address.one]
upstream = "https://git-one-service-reload.example.com"
port = 7418
login = "basic"
git = true
EOF
ctl reload-removed.txt root -X POST http://foblet/reload
test "$(code reload-removed.txt)" = 200
wait_for 10 listening 7418
wait_for 10 closed 7417
wait_for 10 closed 7416

step "Reload broken config" "A reload with a config that does not parse answers 500 with the config error, and the address and key keep working."
printf 'user = \n' | box root sh -c 'cat > /etc/foblet/foblet.toml'
ctl reload-broken.txt root -X POST http://foblet/reload
test "$(code reload-broken.txt)" = 500
grep -q -F '/etc/foblet/foblet.toml: ' "$EVIDENCE/reload-broken.txt"
listening 7418
box dev foblet status > "$EVIDENCE/status-broken.txt" || true
grep -q -F "$key loaded from store" "$EVIDENCE/status-broken.txt"

step "Reload Passbolt" "With Passbolt connected, an item made there shows in foblet list right after a reload answers, without waiting for the next fetch."
cfg <<EOF
user = "dev"
EOF
passbolt user "$email" > /dev/null
pb-connect "$email" > /dev/null
passbolt create "$email" '{"type":"v4","name":"verify-service-reload-item","username":"u","uri":"https://verify-service-reload-item.example.com","password":"p"}' > /dev/null
ctl reload-passbolt.txt root -X POST http://foblet/reload
test "$(code reload-passbolt.txt)" = 200
box dev foblet list > "$EVIDENCE/list-passbolt.txt"
grep -q -F 'verify-service-reload-item' "$EVIDENCE/list-passbolt.txt"

step "Reload waits for first answer" "With a relay holding Passbolt's first answer after a restart, a reload does not answer until the relay lets it through, and then answers 200 with the account's item already listed."
cat > "$EVIDENCE/pb-hold.pl" <<'PERL'
use strict; use IO::Socket::INET; use IO::Select;
my $host = shift; $SIG{CHLD} = 'IGNORE';
open my $f, '>', '/root/pb-hold.pid' or die; print $f $$; close $f;
my $srv = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => 443, Listen => 20, ReuseAddr => 1) or die "listen: $!";
while (my $c = $srv->accept) {
  next if fork;
  select(undef, undef, undef, 0.1) while -e '/root/pb-hold';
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
pbip=$(box root getent hosts passbolt.example.com | cut -d' ' -f1)
test -n "$pbip"
box put "$EVIDENCE/pb-hold.pl" /root/pb-hold.pl
box root sh -c "touch /root/pb-hold; echo '127.0.0.1 passbolt.example.com' >> /etc/hosts; setsid perl /root/pb-hold.pl $pbip > /dev/null 2>&1 < /dev/null &"
wait_for 10 box root bash -c 'exec 3<>/dev/tcp/127.0.0.1/443'
box root systemctl restart foblet
wait_for 10 box root test -S /run/foblet/control.sock
: > "$EVIDENCE/reload-first.txt"
ctl reload-first.txt root -X POST http://foblet/reload &
reload_pid=$!
if wait_for 3 test -s "$EVIDENCE/reload-first.txt" > /dev/null; then exit 1; fi
kill -0 "$reload_pid"
test ! -s "$EVIDENCE/reload-first.txt"
box dev foblet list > "$EVIDENCE/list-held.txt"
if grep -q 'verify-service-reload-item' "$EVIDENCE/list-held.txt"; then exit 1; fi
box root rm -f /root/pb-hold
wait "$reload_pid"
test "$(code reload-first.txt)" = 200
box dev foblet list > "$EVIDENCE/list-first.txt"
grep -q -F 'verify-service-reload-item' "$EVIDENCE/list-first.txt"
box root sh -c 'kill -- -$(cat /root/pb-hold.pid)' || true

step "Stop service" "systemctl stop ends the service with its Result success, and the service is inactive."
box root systemctl stop foblet
test "$(box root systemctl show foblet -p Result --value)" = success
test "$(box root systemctl show foblet -p ActiveState --value)" = inactive

step "Refuse to start" "With a store format that foblet cannot read the service fails to start and its log says so; with a config that has an error it fails again, with the error."
cp_format=$(box root cat /var/lib/foblet/format.json)
printf '{"version":2,"sealing":"none"}' | box root sh -c 'cat > /var/lib/foblet/format.json'
if box root systemctl start foblet; then exit 1; fi
box root systemctl stop foblet || true
box root journalctl -u foblet -o cat --no-pager > "$EVIDENCE/journal-format.txt"
grep -q 'the store in /var/lib/foblet has format 2 with sealing "none", which this version of foblet cannot read' "$EVIDENCE/journal-format.txt"
printf '%s' "$cp_format" | box root sh -c 'cat > /var/lib/foblet/format.json'
printf 'user = \n' | box root sh -c 'cat > /etc/foblet/foblet.toml'
if box root systemctl start foblet; then exit 1; fi
box root systemctl stop foblet || true
box root journalctl -u foblet -o cat --no-pager > "$EVIDENCE/journal-config.txt"
grep -q '/etc/foblet/foblet.toml: ' "$EVIDENCE/journal-config.txt"

step "Start over old sockets" "A service that finds old files at its socket paths starts anyway; one that cannot remove an old socket file fails to start."
cfg <<EOF
user = "dev"
EOF
box root sh -c 'mkdir -p /run/foblet && touch /run/foblet/ssh.sock /run/foblet/control.sock /run/foblet/api.sock'
box root systemctl reset-failed foblet
box root systemctl start foblet
test "$(box root systemctl show foblet -p ActiveState --value)" = active
ctl status-restarted.txt dev http://foblet/status
test "$(code status-restarted.txt)" = 200
box root systemctl stop foblet
box root sh -c 'rm -f /run/foblet/ssh.sock; mkdir -p /run/foblet/ssh.sock/blocked'
if box root systemctl start foblet; then exit 1; fi
box root systemctl stop foblet || true
box root journalctl -u foblet -o cat --no-pager > "$EVIDENCE/journal-socket.txt"
grep -q '/run/foblet/ssh.sock' "$EVIDENCE/journal-socket.txt"
