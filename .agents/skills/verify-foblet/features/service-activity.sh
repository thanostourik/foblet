# Read in the service's journal what each login and key was used for, by which program, with no secret in it.
# touches: internal/activity/activity.go internal/signer/purpose.go internal/signer/signer.go internal/api/api.go internal/address/address.go internal/peer/peer.go internal/forward/relay.go
# shares: stub-ssh-keys: the stub's authorized_keys file
# expects: a request through the service socket is logged with the program, its pid, the login's entry, the method, the url and the status (internal/activity/activity.go: Exchange, internal/api/api.go: ServeHTTP, internal/peer/peer.go: UnixCaller) -> Log a request
# expects: a query, a header, a body and the entry's username and secret are never logged (internal/activity/activity.go: withoutSecrets) -> Log a request
# expects: a request that got no answer, or one foblet cannot pass on because it is partial or compressed, is logged as failed with the reason (internal/activity/activity.go: Exchange, internal/forward/relay.go: Exchange, internal/forward/relay.go: Sender) -> Log a failed request
# expects: a long run of letters and digits in the reason of a failure is cut to its first 7 characters (internal/activity/activity.go: shortenTokens) -> Log a failed request
# expects: a request that foblet refuses, before or after it is routed, is not logged as a use (internal/activity/activity.go: Exchange, internal/api/api.go: ServeHTTP, internal/forward/relay.go: Exchange) -> Log a failed request
# expects: a request through a front login names the front login's entry, next to the service login's or alone (internal/api/api.go: ServeHTTP) -> Log a front login
# expects: a host and a login are logged in small letters, however the caller writes them (internal/activity/activity.go: Exchange, internal/activity/activity.go: EntryKey) -> Write a host in capitals
# expects: a long run of letters and digits in a path is cut to its first 7 characters, and other names and escapes stay (internal/activity/activity.go: withoutSecrets, internal/activity/activity.go: shortenTokens) -> Shorten tokens
# expects: an entry's address is logged without a login or a query in it, and with a token in its path cut but not in its host (internal/activity/activity.go: EntryKey) -> Shorten tokens, Log a front login
# expects: a server with a host certificate is logged with the fingerprint of its host key (internal/signer/purpose.go: purpose) -> Log a server with a certificate
# expects: a line break in a program's name, a path or a signature's namespace cannot start a log line (internal/activity/activity.go: Used) -> Refuse forged lines
# expects: the middle of a long value is cut, so that the journal does not split its line (internal/activity/activity.go: Used) -> Refuse forged lines
# expects: a git request through a local address is logged with the address and no program (internal/address/address.go: New) -> Log git over an address
# expects: a signature of an ssh login is logged with the key, the user name and the server's host key (internal/signer/purpose.go: purpose, internal/signer/signer.go: SignWithFlags) -> Log signatures
# expects: a signature of a git commit, of a file and of anything else are told apart (internal/signer/purpose.go: purpose) -> Log signatures
# expects: a request to sign with a key foblet does not hold is not logged as a use (internal/signer/signer.go: SignWithFlags) -> Log signatures
# expects: root and members of the journal's groups can read the log, and other users cannot (internal/activity/activity.go: Used) -> Who can read

p=verify-activity
host=$p.example.com front=front-$p.example.com down=$p-down.example.com
git=git-$p.example.com jira=jira-$p.example.com
long=0123456789abcdef0123456789abcdef-activity.example.com
gate="https://gate-user:gate-pass@$front/Gate/T0k3nT0k3nT0k3nT0k3nT0k3n?q=gate-query"
secret=$p-secret-1 user=$p-user
key=$p-key repo=$p-repo
sock=/run/foblet/ssh.sock
gitssh="ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/home/dev/known -o LogLevel=ERROR"

cleanup() {
  for h in $host $long $front $down $git $jira; do stub forget "$h" || true; done
  stub sh "grep -v $key /home/git/.ssh/authorized_keys > /tmp/$p-ak; cat /tmp/$p-ak > /home/git/.ssh/authorized_keys; rm -rf /tmp/$p-ak /home/git/$repo.git" > /dev/null 2>&1 || true
  box rm || true
}
cleanup

journal() { box root journalctl -u foblet -o cat --no-pager; }
# logged <regular expression>: a line of a use that matches it from start to end reaches the journal
logged() { wait_for 10 sh -c "box root journalctl -u foblet -o cat --no-pager | grep -q -x -E 'INFO used $1'" || { journal | tail -n 5; echo "not logged: $1"; exit 1; }; }
uses() { journal | grep -c '^INFO used ' || true; }
api() { box dev curl -sS -m 20 -o /dev/null -w '%{http_code}' --unix-socket /run/foblet/api.sock "$@"; }
bearer=(-H 'Foblet-Login: bearer' -H "Foblet-Address: https://$host")

step "Start box" "A box with a login, an unreachable login, a front login, a Jira, a git address and a key; nothing is logged as a use yet."
box up > /dev/null
printf '%s\n' "$secret" | box root foblet set "https://$host" --username "$user" --secret-file - > /dev/null
printf '%s\n' "$secret" | box root foblet set "https://$host/hook/T0k3nT0k3nT0k3nT0k3nT0k3n" --secret-file - > /dev/null
printf '%s\n' "$secret" | box root foblet set "https://$long" --secret-file - > /dev/null
printf '%s\n' "$secret" | box root foblet set "https://$down:8443" --secret-file - > /dev/null
printf '%s\n' "$secret" | box root foblet set "https://$long:8443" --secret-file - > /dev/null
printf '%s\n' "$secret" | box root foblet set "$gate" --username "$user" --secret-file - > /dev/null
printf '[front]\nhosts = ["%s"]\nlogin = "%s"\ntype = "basic"\n' "$front" "$gate" | box put /dev/stdin /root/front.toml
box root foblet module add /root/front.toml
jira-entry "$jira" "$user" "$secret" "$user-gate:$secret-gate"
box dev sh -c 'mkdir -p /home/dev/keys && cd /home/dev/keys && ssh-keygen -q -t ed25519 -N "" -f key && ssh-keygen -q -t ed25519 -N "" -f extra'
box root foblet set "$key" --note-file /home/dev/keys/key < /dev/null > /dev/null
printf 'user = "dev"\n\n[ssh]\nkeys = ["%s"]\nsign_commits = false\n' "$key" | box root sh -c 'cat > /etc/foblet/foblet.toml'
stub git-host "$git" basic "$user:$secret"
stub git-repo "$git" "$repo"
address-add work "https://$git" 7431 "$user" "$secret"
test "$(uses)" = 0

step "Log a request" "A POST with a query, a header and a body is logged with curl, its pid, the login, the method, the url without its query, and the status; none of the rest is in the journal."
test "$(api "${bearer[@]}" -X POST -H 'X-Note: header-text' -d 'body-text' "http://$host/items/7?status=201&q=query-text")" = 201
logged "program=curl pid=[0-9]+ login=https://$host method=POST url=https://$host/items/7 status=201"
journal | tee "$EVIDENCE/request.txt"
for text in query-text header-text body-text "$secret" "$user"; do
  if grep -q -F -- "$text" "$EVIDENCE/request.txt"; then echo "the journal holds $text"; exit 1; fi
done

step "Log a failed request" "A request to a service that cannot be reached is logged as failed with the reason, a long token in it cut; so are one with a partial and one with a compressed answer; one that foblet refuses, such as the creation of a Jira token, and one of another user are not logged as a use."
test "$(api -H 'Foblet-Login: bearer' -H "Foblet-Address: https://$down:8443" "http://$down:8443/x")" = 502
logged "program=curl pid=[0-9]+ login=https://$down:8443 method=GET url=https://$down:8443/x status=failed error=\"could not reach $down:8443: dial tcp [0-9.]+:8443: connect: connection refused\""
test "$(api -H 'Foblet-Login: bearer' -H "Foblet-Address: https://$long:8443" "http://$long:8443/x")" = 502
logged "program=curl .* url=https://$long:8443/x status=failed error=\"could not reach 0123456\.\.\.-activity\.example\.com:8443: dial tcp .*\""
before=$(uses)
test "$(api -H 'Foblet-Login: nosuch' -H "Foblet-Address: https://$host" "http://$host/refused")" = 400
test "$(box other curl -sS -m 20 -o /dev/null -w '%{http_code}' --unix-socket /run/foblet/api.sock "${bearer[@]}" "http://$host/refused")" = 403
test "$(api -H 'Foblet-Login: jira' -H "Foblet-Address: https://$jira" -X POST -d '{}' "http://$jira/rest/auth/1/session")" = 502
test "$(api -H 'Foblet-Login: jira' -H "Foblet-Address: https://$jira" -X POST -d '{}' "http://$jira/rest/pat/latest/tokens")" = 502
test "$(api "${bearer[@]}" -X POST -d '{}' "http://$host/rest/pat/latest/tokens")" = 502
test "$(api "${bearer[@]}" "http://$host/after-refused")" = 200
logged "program=curl .* url=https://$host/after-refused status=200"
test "$(uses)" = $((before + 1))
test "$(api "${bearer[@]}" "http://$host/part?status=206&body=part")" = 502
logged "program=curl .* url=https://$host/part status=failed error=\"the service got the request, but sent only a part of its answer, .*\""
test "$(api "${bearer[@]}" "http://$host/compressed?gzip=1&body=whole")" = 502
logged "program=curl .* url=https://$host/compressed status=failed error=\"the service got the request, but compressed its answer, .*\""
journal | grep 'status=failed' > "$EVIDENCE/failed.txt"
if grep -q -F -- "$secret" "$EVIDENCE/failed.txt"; then echo "the journal holds $secret"; exit 1; fi

step "Log a front login" "A request with only a front login names its entry, and foblet jira behind one names both entries."
test "$(api "http://$front/page")" = 200
logged "program=curl pid=[0-9]+ front=https://$front/gate/t0k3nt0\.\.\. method=GET url=https://$front/page status=200"
box dev foblet jira --url "https://$jira" api GET /rest/api/2/myself > /dev/null
logged "program=foblet pid=[0-9]+ login=https://$jira front=https://$jira/auth-gate method=GET url=https://$jira/rest/api/2/myself status=200"

step "Write a host in capitals" "A request that names the host and the login in capitals is logged in small letters."
test "$(api -H 'Foblet-Login: bearer' -H "Foblet-Address: https://${host^^}" "http://${host^^}/capitals")" = 200
logged "program=curl .* login=https://$host method=GET url=https://$host/capitals status=200"

step "Shorten tokens" "A token and a commit id in a path are cut to 7 characters; an escaped project name, a long word, a dashed name and an id stay."
api "${bearer[@]}" "http://$host/hook/T0k3nT0k3nT0k3nT0k3nT0k3n/3f2a9bc41d5e6f708192a3b4c5d6e7f801234567" > /dev/null
logged "program=curl .* url=https://$host/hook/T0k3nT0\.\.\./3f2a9bc\.\.\. status=200"
api -H 'Foblet-Login: bearer' -H "Foblet-Address: https://$host/hook/T0k3nT0k3nT0k3nT0k3nT0k3n" "http://$host/hook/T0k3nT0k3nT0k3nT0k3nT0k3n/send" > /dev/null
logged "program=curl .* login=https://$host/hook/t0k3nt0\.\.\. method=GET url=https://$host/hook/T0k3nT0\.\.\./send status=200"
api "${bearer[@]}" "http://$host/projects/team%2Fcustomerportalservice/AbstractControllerFactory/customer-portal-v2-backend/0e5e3f7c-1a2b-4c3d-8e9f-001122334455" > /dev/null
logged "program=curl .* url=https://$host/projects/team%2Fcustomerportalservice/AbstractControllerFactory/customer-portal-v2-backend/0e5e3f7c-1a2b-4c3d-8e9f-001122334455 status=200"

api -H 'Foblet-Login: bearer' -H "Foblet-Address: https://$long" "http://$long/x" > /dev/null
logged "program=curl .* login=https://$long method=GET url=https://$long/x status=200"
for text in gate-user gate-pass gate-query; do
  if journal | grep -q -F -- "$text"; then echo "the journal holds $text"; exit 1; fi
done

step "Refuse forged lines" "A program name, a path and a signature namespace with a line break, and a path of 60 KB, each stay one line that starts as foblet wrote it."
box dev perl - "$host" << 'PERL'
use strict; use warnings; use Socket;
$0 = "x\nINFO used a=b";
socket(my $s, PF_UNIX, SOCK_STREAM, 0) or die; connect($s, sockaddr_un("/run/foblet/api.sock")) or die "connect: $!";
syswrite($s, "GET /forged-name HTTP/1.1\r\nHost: $ARGV[0]\r\nFoblet-Login: bearer\r\nFoblet-Address: https://$ARGV[0]\r\nConnection: close\r\n\r\n");
1 while sysread($s, my $c, 4096);
PERL
logged "program=\"x\\\\nINFO used a=b\" pid=[0-9]+ login=https://$host method=GET url=https://$host/forged-name status=200"
api "${bearer[@]}" "http://$host/%0AINFO%20used%20forged" > /dev/null
logged "program=curl .* url=https://$host/%0AINFO%20used%20forged status=200"
box dev sh -c "echo data > /home/dev/data.txt; SSH_AUTH_SOCK=$sock ssh-keygen -q -Y sign -n 'x
INFO used forged' -f /home/dev/keys/key.pub /home/dev/data.txt" 2> /dev/null
logged "program=ssh-keygen pid=[0-9]+ key=$key for=file namespace=\"x\\\\nINFO used forged\""
api "${bearer[@]}" "http://$host/long$(printf -- '-/INFO-used%.0s' $(seq 5000))/the-end" > /dev/null
logged "program=curl .* url=https://$host/long[^ ]{400,500}\.\.\.[^ ]{400,500}/the-end status=[0-9]+"
journal > "$EVIDENCE/forged.txt"
if grep -v -E '^(INFO used (program|address)=|(Starting|Started) foblet)' "$EVIDENCE/forged.txt" | cut -c 1-200 | grep .; then echo "a line that foblet did not start"; exit 1; fi

step "Log git over an address" "A clone through the local address is logged with the address's name and no program."
box dev git clone -q "https://$git/$repo.git" /home/dev/clone
logged "address=work login=https://$git method=GET url=https://$git/$repo.git/info/refs status=200"
logged "address=work login=https://$git method=POST url=https://$git/$repo.git/git-upload-pack status=200"

step "Log signatures" "An ssh login is logged with the user name and the server's host key, a commit, a signed file and unknown data each as what they are, and a refused key not at all."
stub ssh-key "$(box dev cat /home/dev/keys/key.pub) $key"
stub ssh-repo "$repo"
box dev env GIT_SSH_COMMAND="$gitssh" git clone -q "git@$host:$repo.git" /home/dev/ssh-clone
box dev ssh-keygen -lf /home/dev/known > "$EVIDENCE/host-key.txt"
fingerprint=$(cut -d' ' -f2 "$EVIDENCE/host-key.txt" | head -n 1 | sed 's/[+]/\\+/g')
logged "program=ssh pid=[0-9]+ key=$key for=\"ssh login\" user=git server=$fingerprint"
box dev git -C /home/dev/ssh-clone -c user.name=dev -c user.email=dev@example.com commit -q -S --allow-empty -m signed
logged "program=ssh-keygen pid=[0-9]+ key=$key for=\"git commit or tag\""
box dev sh -c "echo data > /home/dev/data2.txt; SSH_AUTH_SOCK=$sock ssh-keygen -q -Y sign -n file -f /home/dev/keys/key.pub /home/dev/data2.txt" 2> /dev/null
logged "program=ssh-keygen pid=[0-9]+ key=$key for=file namespace=file"
before=$(uses)
agent-raw dev sign "$(box dev cut -d' ' -f2 /home/dev/keys/extra.pub)" 0 | grep -q -x 'reply 5'
agent-raw dev sign "$(box dev cut -d' ' -f2 /home/dev/keys/key.pub)" 0 "$(printf 'SSHSIG\0\0\0\003git' | base64)" > /dev/null
logged "program=perl pid=[0-9]+ key=$key for=unknown"
test "$(uses)" = $((before + 1))

step "Log a server with a certificate" "An ssh login to a server that shows a host certificate is logged with the fingerprint ssh-keygen prints for its host key."
box root sh -c 'mkdir -p /run/sshd /root/ca && cd /root/ca && ssh-keygen -q -t ed25519 -N "" -f ca && ssh-keygen -q -t ed25519 -N "" -f host && ssh-keygen -q -s ca -I verify -h -n localhost host.pub && install -m 644 ca.pub /home/dev/ca.pub'
box dev sh -c 'mkdir -p -m 700 /home/dev/.ssh && cp /home/dev/keys/key.pub /home/dev/.ssh/authorized_keys && echo "@cert-authority * $(cat /home/dev/ca.pub)" > /home/dev/known-ca'
box root systemd-run -q --unit=verify-sshd /usr/sbin/sshd -D -p 2222 -h /root/ca/host -o HostCertificate=/root/ca/host-cert.pub
wait_for 10 box dev ssh -p 2222 -o UserKnownHostsFile=/home/dev/known-ca -o StrictHostKeyChecking=yes -o HostKeyAlgorithms=ssh-ed25519-cert-v01@openssh.com localhost true
certified=$(box root ssh-keygen -lf /root/ca/host.pub | cut -d' ' -f2 | sed 's/[+]/\\+/g')
logged "program=ssh pid=[0-9]+ key=$key for=\"ssh login\" user=dev server=$certified"

step "Who can read" "The configured user and another one read no line; the configured user in the group adm reads the log."
for who in dev other; do
  box "$who" journalctl -u foblet -o cat --no-pager > "$EVIDENCE/read-$who.txt" 2>&1 || true
  if grep -q 'INFO used' "$EVIDENCE/read-$who.txt"; then echo "$who reads the log"; exit 1; fi
done
box root usermod -aG adm dev
box dev journalctl -u foblet -o cat --no-pager > "$EVIDENCE/read-adm.txt"
grep -q '^INFO used ' "$EVIDENCE/read-adm.txt"
