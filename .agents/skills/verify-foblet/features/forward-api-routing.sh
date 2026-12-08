# Send requests through api.sock and see who may use it and which requests foblet routes or refuses before it sends anything.
# touches: internal/api/api.go internal/forward/paths.go internal/peer/peer.go
# covers: api.sock request
# expects: a module's request over api.sock names its service login with Foblet-Login and Foblet-Address, and gets that login (README.md:   **A service through the service socket:** a module sends plain HTTP over `/run/foblet/api.sock`, with the service's host in the `Host` header. foblet sends it on over HTTPS. Two headers name the service login: `Foblet-Login` (`basic`, `bearer`, or `jira`, the login of the jira module) and `Foblet-Address`, the address of the entry. The login goes only to paths under that address. A host behind a front login gets the front login too, and a request with neither login is refused. foblet drops any login header, cookie and `Foblet-` header the caller sends, never passes the service's `Set-Cookie`, trailers or 1xx answers back, does not forward `TRACE`, `CONNECT`, a protocol upgrade or a path with `..` in it, and replaces a login that the service sends back with `x` characters. It does not follow redirects. By hand, with `curl`:) -> Basic login sent, Bearer login sent, Front only, Refuse methods and upgrade, Refuse request shapes, Refuse missing headers, Refuse stay under address
# expects: only the configured user may use api.sock: root and any other user are refused with 403 and the connection is closed (internal/api/api.go: ServeHTTP, internal/peer/peer.go: UnixUID) -> Refuse other users
# expects: every refusal is answered with foblet's message in plain text (internal/api/api.go: fail) -> Refuse other users, Refuse methods and upgrade
# expects: TRACE and CONNECT are refused with 405 (internal/api/api.go: route) -> Refuse methods and upgrade
# expects: a protocol upgrade is refused with 400 (internal/api/api.go: route) -> Refuse methods and upgrade
# expects: a request line with an absolute URI is refused with 400 (internal/api/api.go: route) -> Refuse request shapes
# expects: a Host header that is not a valid host is refused with 400 (internal/api/api.go: route) -> Refuse request shapes
# expects: a path with ".." in it is refused with 400 (internal/api/api.go: route) -> Refuse request shapes
# expects: a request on a host with no front login and neither login header is refused with 400 (internal/api/api.go: route) -> Refuse missing headers
# expects: Foblet-Login without Foblet-Address, or the address without the login, is refused with 400 (internal/api/api.go: route) -> Refuse missing headers
# expects: a login that is not basic, bearer or jira is refused with 400 and the list of logins (internal/api/api.go: route) -> Refuse bad login and address
# expects: an address that does not parse is refused with 400 (internal/api/api.go: route) -> Refuse bad login and address
# expects: an address that is not https is refused with 400 (internal/api/api.go: route, internal/forward/paths.go: ValidAddress) -> Refuse bad login and address
# expects: an address with a username in it is refused with 400 (internal/forward/paths.go: ValidAddress) -> Refuse bad login and address
# expects: an address with a query is refused with 400 (internal/forward/paths.go: ValidAddress) -> Refuse bad login and address
# expects: an address with a fragment is refused with 400 (internal/forward/paths.go: ValidAddress) -> Refuse bad login and address
# expects: an address whose host is not a valid host is refused with 400 (internal/forward/paths.go: ValidAddress) -> Refuse bad login and address
# expects: the login goes only to the address's own host, and to its path or paths under it (internal/api/api.go: route, internal/forward/paths.go: Covers) -> Stay under address
# expects: a login is refused with 403 for another host, for a path outside the address and for a path that only starts with the same letters (internal/forward/paths.go: Covers) -> Refuse stay under address
# expects: a host behind a front login cannot take a login that needs the Authorization header (internal/api/api.go: route, internal/forward/login.go: always) -> Refuse front clash
# expects: a request with no login header to a host behind a front login is routed, and gets the front login (internal/api/api.go: route) -> Front only
# expects: a login for an address that has no entry is refused with 502 and the entry's error (internal/api/api.go: route) -> Refuse no entry
# expects: a request that names basic gets the entry's username and secret as a Basic login, and the address is taken in lower case without its trailing slash (internal/api/api.go: loginFor) -> Basic login sent
# expects: a request that names bearer gets the entry's secret as a Bearer token (internal/api/api.go: loginFor) -> Bearer login sent

r=verify-forward-api-routing.example.com
r2=verify-forward-api-routing-2.example.com
f=verify-forward-api-routing-front.example.com
user=verify-routing-user
secret=verify-routing-secret-1

cleanup() {
  for h in $r $r2 $f; do stub forget "$h" || true; done
  box rm || true
}

# api <name> <curl args...>: a request over api.sock as the configured user; the answer goes to $EVIDENCE/<name>.txt
api() {
  local n=$1
  shift
  box dev curl -s -i --unix-socket /run/foblet/api.sock "$@" > "$EVIDENCE/$n.txt"
}
# answered <name> <status> <text>: the answer has that status and message
answered() {
  test "$(sed -n 1p "$EVIDENCE/$1.txt" | cut -d' ' -f2)" = "$2"
  grep -q -F -- "$3" "$EVIDENCE/$1.txt"
}
last() { stub requests "$1" | jq -c '.[-1]'; }
basic() { printf '%s' "$1:$2" | base64 -w0; }
saveentry() { printf '%s\n' "$3" | box root foblet set "$1" --username "$2" --secret-file - > /dev/null; }
login=(-H "Foblet-Login: basic" -H "Foblet-Address: https://$r")

step "Start box" "A fresh box has an entry for the service, one for a path under it, and a module with a front login for another host."
cleanup
box up > /dev/null
saveentry "https://$r" "$user" "$secret"
saveentry "https://$r/team" verify-routing-team-user verify-routing-team-secret-1
saveentry "https://$f/auth-gate" verify-routing-front-user verify-routing-front-secret-1
printf '[front]\nhosts = ["%s"]\nlogin = "https://%s/auth-gate"\ntype = "basic"\n' "$f" "$f" | box root sh -c 'cat > /root/front-routing.toml'
box root foblet module add /root/front-routing.toml > /dev/null
box dev foblet status | grep -q -F "front login for $f"

step "Refuse other users" "root and the user other, who are not the configured user, are refused over api.sock with 403, a message from foblet and the connection closed."
for who in root other; do
  box "$who" curl -s -i --unix-socket /run/foblet/api.sock "http://$r/x" "${login[@]}" > "$EVIDENCE/who-$who.txt"
  answered "who-$who" 403 'foblet: only the user "dev" may use foblet'"'"'s logins'
  grep -q -i '^Connection: close' "$EVIDENCE/who-$who.txt"
done
test "$(stub requests "$r" | jq length)" -eq 0

step "Refuse methods and upgrade" "TRACE and CONNECT are refused with 405 and a protocol upgrade with 400, each with foblet's own message."
api trace -X TRACE "http://$r/x" "${login[@]}"
answered trace 405 'foblet: TRACE is not forwarded'
api connect -X CONNECT "http://$r/x" "${login[@]}"
answered connect 405 'foblet: CONNECT is not forwarded'
api upgrade -H 'Upgrade: websocket' "http://$r/x" "${login[@]}"
answered upgrade 400 'foblet: a protocol upgrade is not forwarded'

step "Refuse request shapes" "An absolute URI in the request line, an invalid Host header and a path with .. are each refused with 400 and a message."
api absolute --request-target "http://$r/x" "http://$r/x" "${login[@]}"
answered absolute 400 'foblet: send the path in the request line and the service'"'"'s host in the Host header'
api host -H "Host: $r:99999" "http://$r/x" "${login[@]}"
answered host 400 'foblet: the Host header must name the service'
api dots --path-as-is "http://$r/team/../x" -H "Foblet-Login: basic" -H "Foblet-Address: https://$r/team"
answered dots 400 'foblet: a path with ".." is not forwarded'

step "Refuse missing headers" "With neither login header, or only one of them, the request is refused with 400 and no login is added."
api neither "http://$r/x"
answered neither 400 "foblet: no login to add for $r: name one with the Foblet-Login and Foblet-Address headers"
api onlylogin -H "Foblet-Login: basic" "http://$r/x"
answered onlylogin 400 'foblet: the Foblet-Login and Foblet-Address headers go together'
api onlyaddress -H "Foblet-Address: https://$r" "http://$r/x"
answered onlyaddress 400 'foblet: the Foblet-Login and Foblet-Address headers go together'

step "Refuse bad login and address" "An unknown login, and an address that does not parse, is not https, holds a username, a query or a fragment, or has an invalid host, are each refused with 400."
api unknown -H "Foblet-Login: digest" -H "Foblet-Address: https://$r" "http://$r/x"
answered unknown 400 'foblet: there is no login "digest", only basic, bearer, jira'
bad() { # bad <name> <address>
  api "$1" -H "Foblet-Login: basic" -H "Foblet-Address: $2" "http://$r/x"
  answered "$1" 400 'foblet: Foblet-Address must look like https://host or https://host/path'
}
bad unparsable "https://%zz"
bad http "http://$r"
bad userinfo "https://someone@$r"
bad query "https://$r?x=1"
bad emptyquery "https://$r?"
bad fragment "https://$r#top"
bad badhost "https://$r:99999"
test "$(stub requests "$r" | jq length)" -eq 0

step "Stay under address" "A login for https://<host>/team goes to /team and to /team/x, with that entry's login."
api team -H "Foblet-Login: basic" -H "Foblet-Address: https://$r/team" "http://$r/team"
answered team 200 '"path":"/team"'
last "$r" | jq -e --arg v "Basic $(basic verify-routing-team-user verify-routing-team-secret-1)" '.path == "/team" and .headers.Authorization == [$v]' > /dev/null
api teamx -H "Foblet-Login: basic" -H "Foblet-Address: https://$r/team" "http://$r/team/x?y=1"
answered teamx 200 '"path":"/team/x"'
last "$r" | jq -e --arg v "Basic $(basic verify-routing-team-user verify-routing-team-secret-1)" '.path == "/team/x?y=1" and .headers.Authorization == [$v]' > /dev/null

step "Refuse stay under address" "The same login is refused with 403 for a path outside /team, for /teamwork, and for another host, and nothing is sent."
before=$(stub requests "$r" | jq length)
api outside -H "Foblet-Login: basic" -H "Foblet-Address: https://$r/team" "http://$r/other"
answered outside 403 "foblet: the login for https://$r/team is not sent to https://$r/other"
api teamwork -H "Foblet-Login: basic" -H "Foblet-Address: https://$r/team" "http://$r/teamwork"
answered teamwork 403 "foblet: the login for https://$r/team is not sent to https://$r/teamwork"
api otherhost -H "Foblet-Login: basic" -H "Foblet-Address: https://$r" "http://$r2/x"
answered otherhost 403 "foblet: the login for https://$r is not sent to https://$r2/x"
test "$(stub requests "$r" | jq length)" -eq "$before"
test "$(stub requests "$r2" | jq length)" -eq 0

step "Refuse no entry" "A login for an address that has no entry is refused with 502 and the store's error."
api noentry -H "Foblet-Login: basic" -H "Foblet-Address: https://$r/nobody" "http://$r/nobody/x"
answered noentry 502 "foblet: no entry for \"https://$r/nobody\" in the store, and no password manager is connected"

step "Basic login sent" "Naming basic with the address written in capitals and with a trailing slash sends the request with the entry's Basic login."
api basic -H "Foblet-Login: basic" -H "Foblet-Address: https://${r^^}/" "http://$r/a/b?q=1"
answered basic 200 '"path":"/a/b"'
last "$r" | jq -e --arg v "Basic $(basic "$user" "$secret")" '.path == "/a/b?q=1" and .headers.Authorization == [$v]' > /dev/null

step "Bearer login sent" "Naming bearer sends the request with the entry's secret as a Bearer token."
api bearer -H "Foblet-Login: bearer" -H "Foblet-Address: https://$r" "http://$r/c"
answered bearer 200 '"path":"/c"'
last "$r" | jq -e --arg v "Bearer $secret" '.path == "/c" and .headers.Authorization == [$v]' > /dev/null

step "Refuse front clash" "A basic login for a host behind a front login is refused with 400, because both take the Authorization header."
api clash -H "Foblet-Login: basic" -H "Foblet-Address: https://$f" "http://$f/x"
answered clash 400 'puts a front login on'
test "$(stub requests "$f" | jq length)" -eq 0

step "Front only" "A request with neither login header to the host behind the front login is routed, and the service gets only the front login."
api front "http://$f/x"
answered front 200 '"path":"/x"'
last "$f" | jq -e --arg v "Basic $(basic verify-routing-front-user verify-routing-front-secret-1)" '.path == "/x" and .headers.Authorization == [$v]' > /dev/null
