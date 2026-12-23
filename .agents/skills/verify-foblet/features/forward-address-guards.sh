# Use a local address only as the configured user's own program: other users, browsers, proxies, foreign hosts and ".." paths are refused.
# touches: internal/address/address.go internal/forward/paths.go internal/peer/peer.go
# covers: local address request
# expects: a request from a user other than the configured one is refused with 403 (internal/address/address.go: New) -> Refuse other user, Directory service user
# expects: the caller of an IPv4 connection is found in the IPv4 socket table (internal/peer/peer.go: LoopbackUID, socketOwner, procAddress) -> Refuse other user
# expects: the caller of an IPv6 connection is found in the IPv6 socket table (internal/peer/peer.go: LoopbackUID, socketOwner, procAddress) -> Refuse other user
# expects: the caller of an IPv4 address reached through an IPv6 socket is found in the IPv6 socket table (internal/peer/peer.go: LoopbackUID, socketOwner, procAddress) -> Refuse other user
# expects: an idle connection is closed, also one of a user who was refused (internal/address/address.go: New) -> Close idle connection
# expects: TRACE and CONNECT are not forwarded and are answered 405 (internal/address/address.go: New) -> Refuse TRACE and CONNECT
# expects: a request with an Origin header or a Sec-Fetch-Site header is refused with 403 (internal/address/address.go: New) -> Refuse browser request
# expects: a request with an absolute URI is refused with 400 (internal/address/address.go: New) -> Refuse absolute URI
# expects: OPTIONS * is answered 200 by the local address itself and not forwarded, so it never carries the login outside an upstream's path (internal/address/address.go: New) -> Refuse absolute URI
# expects: a request whose path does not start with /, such as GET *, is refused with 400 and not forwarded (internal/address/address.go: New) -> Refuse absolute URI
# expects: a request whose Host is not a local name is refused with 403 (internal/address/address.go: New) -> Refuse foreign Host
# expects: localhost in any letter case and every loopback IP, with or without a port, are local names (internal/address/address.go: isLocalName) -> Accept local names
# expects: 0.0.0.0, a name that only starts with localhost and any other name are not local names (internal/address/address.go: isLocalName) -> Refuse foreign Host
# expects: a path with a ".." segment is refused with 400 (internal/address/address.go: New, internal/forward/paths.go: PathSegments) -> Refuse dot-dot
# expects: a backslash in a path counts as a slash, so a path with a backslash and ".." is refused (internal/forward/paths.go: PathSegments) -> Refuse dot-dot
# expects: the parameters after a semicolon in a segment are not part of it, so "..;x" is a ".." segment (internal/forward/paths.go: PathSegments) -> Refuse dot-dot
# expects: "." and empty segments are skipped, and a segment that only contains dots is no ".." (internal/forward/paths.go: PathSegments) -> Forward odd paths
# expects: a program of the configured user can use the address for anything the service allows, with any method and path (internal/address/address.go: New) -> Use is not limited
# expects: whoever becomes root reads everything foblet holds, so anything that makes a user root defeats foblet (internal/store/store.go: Init) -> Root reads the store
# expects: a user from a directory service is found with id -u when the service starts (internal/config/config.go: UserID) -> Directory service user

host=verify-forward-address-guards.example.com
local=http://127.0.0.1:7412
secret=verify-guards-secret-1
b64=$(printf 'verify-guards-user:%s' "$secret" | base64 -w0)

cleanup() { stub forget "$host" || true; }

# get <file> <curl args...>: a request as dev from inside the box, with the answer's head and body saved
get() {
  local file=$1
  shift
  box dev curl -s -i --max-time 10 "$@" > "$EVIDENCE/$file.txt"
}
# status_is <file> <code>
status_is() { head -n 1 "$EVIDENCE/$1.txt" | grep -q " $2 "; }
# mapped <user>: a request to 127.0.0.1 from an IPv6 socket, as the user
mapped() {
  box "$1" perl -MSocket=pack_sockaddr_in6,PF_INET6,SOCK_STREAM -e 'socket(S, PF_INET6, SOCK_STREAM, 0) or die "socket: $!";
    connect(S, pack_sockaddr_in6(7412, "\0" x 10 . "\xff\xff" . pack("C4", 127, 0, 0, 1))) or die "connect: $!";
    select(S); $| = 1; print "GET /mapped HTTP/1.1\r\nHost: 127.0.0.1:7412\r\nConnection: close\r\n\r\n";
    select(STDOUT); print while <S>;'
}

step "Start box" "A box with a local address on port 7412 for an echo service; the configured user's request is forwarded with the login."
box up > /dev/null
address-add guards "https://$host" 7412 verify-guards-user "$secret"
wait_for 20 box dev curl -sf -o /dev/null "$local/ok"
get ok "$local/ok"
status_is ok 200
stub requests "$host" | jq -e --arg a "Basic $b64" 'any(.[]; .path == "/ok" and .headers.Authorization == [$a])' > /dev/null

step "Refuse other user" "A request from another Linux user is refused with 403, over IPv4, IPv6 and an IPv6 socket to an IPv4 address, while the configured user's are forwarded."
box other curl -s -i --max-time 10 "$local/other4" > "$EVIDENCE/other4.txt"
status_is other4 403
grep -q 'foblet: only the user "dev" may use this address' "$EVIDENCE/other4.txt"
box other curl -s -i --max-time 10 'http://[::1]:7412/other6' > "$EVIDENCE/other6.txt"
status_is other6 403
get dev6 'http://[::1]:7412/dev6'
status_is dev6 200
mapped dev > "$EVIDENCE/dev-mapped.txt"
head -n 1 "$EVIDENCE/dev-mapped.txt" | grep -q ' 200 '
mapped other > "$EVIDENCE/other-mapped.txt"
head -n 1 "$EVIDENCE/other-mapped.txt" | grep -q ' 403 '
grep -q 'only the user "dev" may use this address' "$EVIDENCE/other-mapped.txt"
stub requests "$host" | jq -e 'all(.[]; .path != "/other4" and .path != "/other6")' > /dev/null

step "Close idle connection" "The connection of another Linux user, left open after its 403, is closed by foblet once it has been idle."
box other bash -c 'exec 3<> /dev/tcp/127.0.0.1/7412
printf "GET /idle HTTP/1.1\r\nHost: 127.0.0.1:7412\r\n\r\n" >&3
timeout 15 cat <&3 && echo "closed by foblet"' > "$EVIDENCE/idle.txt" || true
head -n 1 "$EVIDENCE/idle.txt" | grep -q ' 403 '
grep -q -x 'closed by foblet' "$EVIDENCE/idle.txt"

step "Refuse TRACE and CONNECT" "TRACE and CONNECT are answered 405 and never reach the service."
get trace -X TRACE "$local/trace"
status_is trace 405
grep -q 'a local address does not forward TRACE' "$EVIDENCE/trace.txt"
get connect -X CONNECT "$local/connect"
status_is connect 405
grep -q 'a local address does not forward CONNECT' "$EVIDENCE/connect.txt"
stub requests "$host" | jq -e 'all(.[]; .method != "TRACE" and .method != "CONNECT")' > /dev/null

step "Refuse browser request" "A request with an Origin or a Sec-Fetch-Site header is refused with 403, as a page in a browser would send."
get origin -H 'Origin: https://evil.example.com' "$local/origin"
status_is origin 403
grep -q 'a local address is for programs, not for pages in a browser' "$EVIDENCE/origin.txt"
get fetchsite -H 'Sec-Fetch-Site: cross-site' "$local/fetchsite"
status_is fetchsite 403
grep -q 'a local address is for programs, not for pages in a browser' "$EVIDENCE/fetchsite.txt"
stub requests "$host" | jq -e 'all(.[]; .path != "/origin" and .path != "/fetchsite")' > /dev/null

step "Refuse absolute URI" "A request line with a full URL, as a proxy client sends, is refused with 400, and so is GET * with no path; OPTIONS * is answered without being forwarded."
get absolute --request-target "http://127.0.0.1:7412/absolute" "$local/"
status_is absolute 400
grep -q 'a local address is not a proxy: send the path only' "$EVIDENCE/absolute.txt"
stub requests "$host" | jq -e 'all(.[]; .path != "/absolute")' > /dev/null
get star -X OPTIONS --request-target '*' "$local/"
status_is star 200
get getstar --request-target '*' "$local/"
status_is getstar 400
grep -q 'a local address forwards paths that start with /, got "\*"' "$EVIDENCE/getstar.txt"
stub requests "$host" | jq -e 'all(.[]; .method != "OPTIONS" and (.path | startswith("/")))' > /dev/null

step "Accept local names" "localhost in any letter case and loopback IPs, with or without a port, are accepted in the Host header."
n=0
for name in localhost:7412 LocalHost:7412 localhost 127.0.0.1 127.0.0.9:7412 '[::1]:7412' '[::1]'; do
  n=$((n + 1))
  get "local$n" -H "Host: $name" "$local/local$n"
  status_is "local$n" 200
done

step "Refuse foreign Host" "A Host that is no local name, 0.0.0.0 or a name that only starts with localhost, is refused with 403."
n=0
for name in evil.example.com 0.0.0.0:7412 0.0.0.0 localhost.evil.example.com:7412 notlocalhost; do
  n=$((n + 1))
  get "foreign$n" -H "Host: $name" "$local/foreign$n"
  status_is "foreign$n" 403
  grep -q 'a local address is for programs, not for pages in a browser' "$EVIDENCE/foreign$n.txt"
done
stub requests "$host" | jq -e 'all(.[]; (.path | startswith("/foreign") | not))' > /dev/null

step "Refuse dot-dot" "Paths that lead out of the upstream with .., as written, encoded, behind a backslash or with parameters, are refused with 400."
n=0
for path in '/a/../b' '/a/%2e%2e/b' '/a%5c..%5cb' '/..;x=1/b' '/a/..'; do
  n=$((n + 1))
  get "dotdot$n" --path-as-is "$local$path"
  status_is "dotdot$n" 400
  grep -q 'a path with ".." is not forwarded' "$EVIDENCE/dotdot$n.txt"
done
stub requests "$host" | jq -e 'all(.[]; (.path | contains("..") | not) and (.path | contains("%2e") | not))' > /dev/null

step "Forward odd paths" "Paths with ., empty segments and segments that only contain dots are forwarded to the service."
get odd1 --path-as-is "$local/odd/./b//c"
status_is odd1 200
get odd2 --path-as-is "$local/odd..b/..c/.d/...e"
status_is odd2 200
stub requests "$host" | jq -e 'any(.[]; .path == "/odd/./b//c") and any(.[]; .path == "/odd..b/..c/.d/...e")' > /dev/null

step "Use is not limited" "The configured user's program sends POST, PUT and DELETE to paths of its choice, and the service receives each with the login."
for method in POST PUT DELETE PATCH; do
  get "use-$method" -X "$method" --data "verify-guards-$method" "$local/anything/$method"
  status_is "use-$method" 200
done
stub requests "$host" | jq -e --arg a "Basic $b64" '[.[] | select(.path | startswith("/anything/"))] | length == 4 and all(.[]; .headers.Authorization == [$a]) and any(.[]; .method == "PUT" and .body == "verify-guards-PUT")' > /dev/null

step "Root reads the store" "The configured user cannot read the store, but root can read the secret there: whoever becomes root has everything foblet holds."
if box dev ls /var/lib/foblet/entries > "$EVIDENCE/dev-store.txt" 2>&1; then exit 1; fi
grep -qi 'permission denied' "$EVIDENCE/dev-store.txt"
box root sh -c 'cat /var/lib/foblet/entries/*' > "$EVIDENCE/root-store.json"
jq -e -s --arg s "$secret" 'any(.[]; .secret == $s)' "$EVIDENCE/root-store.json" > /dev/null

step "Directory service user" "With the configured user known only to id -u, the restarted service allows that user's uid and refuses dev."
box root sh -c 'printf "#!/bin/sh\nif [ \"\$1\" = -u ] && [ \"\$2\" = verify-ldap-user ]; then echo 1500; exit 0; fi\nexec /usr/bin/id \"\$@\"\n" > /usr/local/bin/id && chmod 755 /usr/local/bin/id'
if box root grep -q verify-ldap-user /etc/passwd; then exit 1; fi
box root sh -c "sed -i 's/^user = .*/user = \"verify-ldap-user\"/' /etc/foblet/foblet.toml && systemctl restart foblet"
wait_for 20 box root setpriv --reuid 1500 --regid 1500 --clear-groups curl -sf -o /dev/null "$local/ldap-ready"
box root foblet status > "$EVIDENCE/status.txt"
grep -q 'verify-ldap-user' "$EVIDENCE/status.txt"
box root setpriv --reuid 1500 --regid 1500 --clear-groups curl -s -i --max-time 10 "$local/ldap" > "$EVIDENCE/ldap-user.txt"
head -n 1 "$EVIDENCE/ldap-user.txt" | grep -q ' 200 '
get ldap-dev "$local/ldap-dev"
status_is ldap-dev 403
grep -q 'only the user "verify-ldap-user" may use this address' "$EVIDENCE/ldap-dev.txt"
