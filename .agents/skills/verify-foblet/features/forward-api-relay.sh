# Send requests through the service socket, api.sock: foblet sends them on over HTTPS with the login added, and passes the answer back without secrets.
# touches: internal/api/api.go internal/forward/hide.go internal/forward/relay.go
# covers: api.sock request
# expects: a request over api.sock goes on over HTTPS to the service named by the Host header, with its method, path, query and body, and the answer comes back (internal/api/api.go: exchange, internal/forward/relay.go: Forward, Sender) -> Send on
# expects: the caller's Authorization and Cookie headers are dropped and the login's Authorization is added (internal/forward/relay.go: outgoing, outgoingHeader) -> Strip request headers
# expects: the caller's Forwarded, X-Forwarded-For, X-Forwarded-Host and X-Forwarded-Proto headers are dropped (internal/forward/relay.go: outgoingHeader) -> Strip request headers
# expects: every Foblet- header of the caller is dropped (internal/forward/relay.go: outgoingHeader) -> Strip request headers
# expects: the headers named by Connection and the hop-by-hop headers are dropped (internal/forward/relay.go: dropHopByHop, hopByHop) -> Strip request headers
# expects: the service is asked for plain answers with Accept-Encoding identity, whatever the caller asked (internal/forward/relay.go: outgoingHeader) -> Strip request headers
# expects: the caller's Range, Request-Range and If-Range headers are dropped, so a login that the service sends back cannot be fetched in unblanked parts (internal/forward/relay.go: outgoingHeader) -> Refuse partial answers
# expects: a 206 answer, which nobody asked for, is answered 502 without the part it holds (internal/forward/relay.go: Exchange) -> Refuse partial answers
# expects: an answer the service compressed anyway is answered 502, as nothing can blank the login out of it (internal/forward/relay.go: Exchange) -> Refuse compressed answer
# expects: an answer whose Content-Encoding is identity is passed on (internal/forward/relay.go: Exchange) -> Refuse compressed answer
# expects: a host behind a front login gets the front login too (internal/api/api.go: exchange) -> Front login
# expects: the front login is blanked out of the answer, as the secret and as its Basic value (internal/api/api.go: exchange, internal/forward/relay.go: Exchange, internal/forward/hide.go: HideSecrets) -> Front login
# expects: a front login that an error quotes is blanked out of that error (internal/api/api.go: exchange, internal/forward/hide.go: HideInError) -> Hide front login in error
# expects: the login the service sends back in an answer header is replaced with x characters (internal/forward/hide.go: HideSecrets) -> Hide login
# expects: the login the service sends back in an answer body is replaced with x characters (internal/forward/hide.go: HideSecrets) -> Hide login
# expects: a bearer token saved with spaces around it is sent without them, and is blanked out of the answer (internal/forward/login.go: RoundTrip) -> Hide token saved with spaces
# expects: a login that an error quotes is blanked out of that error (internal/forward/relay.go: Exchange, internal/forward/hide.go: HideInError) -> Hide login in error
# expects: a service that switches protocols is refused with 502 and its connection is closed (internal/forward/relay.go: Exchange) -> Refuse 101
# expects: the service's Set-Cookie, trailers, 1xx answers and hop-by-hop answer headers are not passed back (internal/forward/relay.go: relay, dropHopByHop) -> Drop answer extras
# expects: an answer without a Content-Type stays without one (internal/forward/relay.go: relay) -> Keep no Content-Type
# expects: an answer cut short is cut short for the caller too and never looks complete (internal/forward/relay.go: relay) -> Cut-short answer
# expects: a redirect is passed back as it is and not followed (internal/forward/relay.go: Sender) -> Do not follow redirects
# expects: a service that cannot be reached is answered 502 with the host's name (internal/forward/relay.go: Sender, Forward) -> Unreachable service
# expects: the login of the jira module works through api.sock, also behind a front login (internal/api/api.go: exchange) -> Jira login

h=verify-forward-api-relay.example.com
h1=h1-verify-forward-api-relay.example.com
fh=verify-forward-api-relay-front.example.com
fh1=h1-verify-forward-api-relay-front.example.com
jh=jira-verify-forward-api-relay.example.com
sh=verify-forward-api-relay-spaces.example.com
sh1=h1-verify-forward-api-relay-spaces.example.com
dead=verify-forward-api-relay.invalid
secret=verify-relay-secret-1
fsecret=verify-front-secret-1
b64=$(printf 'verify-relay-user:%s' "$secret" | base64 -w0)
fb64=$(printf 'verify-front-user:%s' "$fsecret" | base64 -w0)

cleanup() { for name in "$h" "$h1" "$fh" "$fh1" "$jh" "$sh" "$sh1" "$dead"; do stub forget "$name" || true; done; }

api() { box dev curl -s -i --max-time 15 --unix-socket /run/foblet/api.sock "$@"; }
# status_is <file> <code>; head <file> <name>: a header's line; body <file>: the body
status_is() { head -n 1 "$EVIDENCE/$1.txt" | grep -q " $2 "; }
header_line() { tr -d '\r' < "$EVIDENCE/$1.txt" | sed '/^$/q' | grep -i "^$2:" || true; }
body() { tr -d '\r' < "$EVIDENCE/$1.txt" | sed '1,/^$/d'; }
entry() { printf '%s\n' "$3" | box root foblet set "$1" --username "$2" --secret-file - > /dev/null; }
x() { printf 'x%.0s' $(seq 1 "$1"); }
login() { printf -- '-H\nFoblet-Login: basic\n-H\nFoblet-Address: https://%s\n' "$1"; }

step "Start box" "A box with logins for the echo hosts, and a module with a front login for two of them."
box up > /dev/null
entry "https://$h" verify-relay-user "$secret"
entry "https://$h1" verify-relay-user "$secret"
entry "https://$dead" verify-relay-user "$secret"
entry "https://$fh/auth-gate" verify-front-user "$fsecret"
printf '[front]\nhosts = ["%s", "%s"]\nlogin = "https://%s/auth-gate"\ntype = "basic"\n' "$fh" "$fh1" "$fh" | box root sh -c 'cat > /root/verify-api-relay-front.toml'
box root foblet module add /root/verify-api-relay-front.toml > /dev/null

step "Send on" "A POST over api.sock with Foblet-Login basic reaches the HTTPS service with its method, path, query and body, and the service sees the login."
api -X POST -H 'Foblet-Login: basic' -H "Foblet-Address: https://$h" --data 'verify-relay-body' "http://$h/p/q?x=1" > "$EVIDENCE/send.txt"
status_is send 200
body send | jq -e --arg h "$h" '.method == "POST" and .path == "/p/q" and .query == "x=1" and .body == "verify-relay-body" and .host == $h' > /dev/null
stub requests "$h" | jq -e --arg a "Basic $b64" '.[-1] | .path == "/p/q?x=1" and .method == "POST" and .headers.Authorization == [$a]' > /dev/null

step "Strip request headers" "Authorization, Cookie, Forwarded, X-Forwarded-, Foblet- and hop-by-hop headers of the caller do not reach the service, and it is asked for identity encoding."
api -H 'Foblet-Login: basic' -H "Foblet-Address: https://$h" -H 'Authorization: Bearer verify-caller-token' -H 'Cookie: c=1' -H 'Foblet-Extra: z' \
  -H 'Connection: close, X-Hop' -H 'X-Hop: 1' -H 'Keep-Alive: 5' -H 'TE: trailers' -H 'Proxy-Authorization: Basic eDp5' -H 'Accept-Encoding: gzip' -H 'X-Keep: yes' \
  -H 'Forwarded: for=192.0.2.1' -H 'X-Forwarded-For: 192.0.2.1' -H 'X-Forwarded-Host: evil.example.com' -H 'X-Forwarded-Proto: http' \
  "http://$h/headers" > "$EVIDENCE/headers.txt"
status_is headers 200
stub requests "$h" | jq -c '.[-1].headers' > "$EVIDENCE/seen-headers.json"
jq -e --arg a "Basic $b64" '.Authorization == [$a] and (has("Cookie") | not)' "$EVIDENCE/seen-headers.json" > /dev/null
jq -e '[keys[] | select(startswith("Foblet-"))] | length == 0' "$EVIDENCE/seen-headers.json" > /dev/null
jq -e '[keys[] | select(. == "Forwarded" or startswith("X-Forwarded-"))] | length == 0' "$EVIDENCE/seen-headers.json" > /dev/null
jq -e '(has("X-Hop") | not) and (has("Keep-Alive") | not) and (has("Te") | not) and (has("Proxy-Authorization") | not)' "$EVIDENCE/seen-headers.json" > /dev/null
jq -e '.["Accept-Encoding"] == ["identity"] and .["X-Keep"] == ["yes"]' "$EVIDENCE/seen-headers.json" > /dev/null

step "Front login" "A request with no login headers to a host behind a front login reaches it with the front login, which the answer then blanks out."
api -G --data-urlencode "body=$fsecret" --data-urlencode "header=X-Echo:$fb64" "http://$fh/front" > "$EVIDENCE/front.txt"
status_is front 200
stub requests "$fh" | jq -e --arg a "Basic $fb64" '.[-1] | .headers.Authorization == [$a]' > /dev/null
test "$(body front)" = "$(x ${#fsecret})"
test "$(header_line front X-Echo | tr -d '\r')" = "X-Echo: $(x ${#fb64})"
if grep -q -e "$fsecret" -e "$fb64" "$EVIDENCE/front.txt"; then exit 1; fi

step "Hide login" "The login that the service sends back in a header and in the body comes back as x characters of the same length."
api -G -H 'Foblet-Login: basic' -H "Foblet-Address: https://$h" --data-urlencode "body=pre $secret post $secret" --data-urlencode "header=X-Echo:$secret" "http://$h/hide" > "$EVIDENCE/hide.txt"
status_is hide 200
test "$(body hide)" = "pre $(x ${#secret}) post $(x ${#secret})"
test "$(header_line hide X-Echo)" = "X-Echo: $(x ${#secret})"
grep -q "^Content-Length: $((10 + 2 * ${#secret}))" "$EVIDENCE/hide.txt"
if grep -q "$secret" "$EVIDENCE/hide.txt"; then exit 1; fi

step "Hide token saved with spaces" "A bearer token saved with a space before and after it reaches the service without them, over HTTP/1.1 and HTTP/2, and comes back as x characters."
for host in "$sh1" "$sh"; do
  entry "https://$host" verify-relay-user "  $secret "
  api -H 'Foblet-Login: bearer' -H "Foblet-Address: https://$host" "http://$host/spaces" > "$EVIDENCE/spaces-$host.txt"
  status_is "spaces-$host" 200
  if grep -q "$secret" "$EVIDENCE/spaces-$host.txt"; then exit 1; fi
  body "spaces-$host" | jq -e --arg a "Bearer $(x ${#secret})" '.headers.Authorization == [$a]' > /dev/null
  stub requests "$host" | jq -e --arg a "Bearer $secret" '.[-1].headers.Authorization == [$a]' > /dev/null
done

step "Refuse partial answers" "Two requests for the two halves of an answer that holds the login each get the whole answer, with the login blanked out."
box dev curl -s -i -G --max-time 15 -H 'Range: bytes=0-9' --data-urlencode "body=$secret" "https://$h/range" > "$EVIDENCE/range-direct.txt"
status_is range-direct 206
test "$(body range-direct)" = "${secret:0:10}"
n=0
for range in 'Range: bytes=0-9' 'Range: bytes=10-' 'Request-Range: bytes=0-9'; do
  n=$((n + 1))
  api -G -H 'Foblet-Login: basic' -H "Foblet-Address: https://$h" -H "$range" --data-urlencode "body=$secret" "http://$h/range" > "$EVIDENCE/range$n.txt"
  status_is "range$n" 200
  test "$(body "range$n")" = "$(x ${#secret})"
  stub requests "$h" | jq -e '.[-1] | (.path | startswith("/range")) and (.headers | (has("Range") or has("Request-Range")) | not)' > /dev/null
done
api -H 'Foblet-Login: basic' -H "Foblet-Address: https://$h" -H 'If-Range: "verify"' "http://$h/if-range" > "$EVIDENCE/if-range.txt"
status_is if-range 200
stub requests "$h" | jq -e '.[-1] | .path == "/if-range" and (.headers | has("If-Range") | not)' > /dev/null
api -G -H 'Foblet-Login: basic' -H "Foblet-Address: https://$h" --data-urlencode "body=${secret:0:10}" --data-urlencode 'status=206' "http://$h/part" > "$EVIDENCE/part.txt"
status_is part 502
grep -q 'foblet: the service got the request, but sent only a part of its answer' "$EVIDENCE/part.txt"
if grep -q "${secret:0:10}" "$EVIDENCE/part.txt"; then exit 1; fi

step "Refuse compressed answer" "An answer that the service compressed although it was asked not to is answered 502 without its body; one marked identity is passed on."
box dev curl -s -G --max-time 15 --data-urlencode "body=$secret" --data-urlencode 'gzip=1' "https://$h/gzip" | gunzip > "$EVIDENCE/gzip-direct.txt"
test "$(cat "$EVIDENCE/gzip-direct.txt")" = "$secret"
api -G -H 'Foblet-Login: basic' -H "Foblet-Address: https://$h" --data-urlencode "body=$secret" --data-urlencode 'gzip=1' "http://$h/gzip" > "$EVIDENCE/gzip.txt"
status_is gzip 502
grep -a -q 'foblet: the service got the request, but compressed its answer' "$EVIDENCE/gzip.txt"
api -G -H 'Foblet-Login: basic' -H "Foblet-Address: https://$h" --data-urlencode "body=$secret" --data-urlencode 'header=Content-Encoding:identity' "http://$h/identity" > "$EVIDENCE/identity.txt"
status_is identity 200
test "$(body identity)" = "$(x ${#secret})"

step "Hide login in error" "A service that answers something that is no HTTP and quotes the login gets a 502 whose message has the login blanked out."
api -G -H 'Foblet-Login: basic' -H "Foblet-Address: https://$h1" --data-urlencode "garbage=pre-$secret-post" "http://$h1/garbage" > "$EVIDENCE/garbage.txt"
status_is garbage 502
grep -q "could not reach $h1" "$EVIDENCE/garbage.txt"
grep -q "pre-$(x ${#secret})-post" "$EVIDENCE/garbage.txt"
if grep -q "$secret" "$EVIDENCE/garbage.txt"; then exit 1; fi

step "Hide front login in error" "The same, behind a front login: the error has the front login blanked out."
api -G --data-urlencode "garbage=pre-$fsecret-post" "http://$fh1/garbage" > "$EVIDENCE/garbage-front.txt"
status_is garbage-front 502
grep -q "could not reach $fh1" "$EVIDENCE/garbage-front.txt"
grep -q "pre-$(x ${#fsecret})-post" "$EVIDENCE/garbage-front.txt"
if grep -q "$fsecret" "$EVIDENCE/garbage-front.txt"; then exit 1; fi

step "Refuse 101" "A service that answers 101 Switching Protocols is answered 502, never handing over the connection."
api -G -H 'Foblet-Login: basic' -H "Foblet-Address: https://$h1" --data-urlencode "status=101" "http://$h1/switch" > "$EVIDENCE/switch.txt"
status_is switch 502
grep -q 'the service switched protocols, which is not forwarded' "$EVIDENCE/switch.txt"

step "Drop answer extras" "Set-Cookie, a trailer, a 103 answer and hop-by-hop headers of the answer are not passed back, while other headers are."
query=(--data-urlencode 'early=X-Early:e' --data-urlencode 'header=Set-Cookie:s=1' --data-urlencode 'header=X-K:v' --data-urlencode 'header=Connection:X-Resp' --data-urlencode 'header=X-Resp:1' --data-urlencode 'header=Keep-Alive:timeout=5' --data-urlencode 'trailer=X-Trail:t' --data-urlencode 'body=extras')
box dev curl -s -i -G --max-time 15 "${query[@]}" "https://$h1/extras" > "$EVIDENCE/direct.txt"
grep -qi '^Set-Cookie: s=1' "$EVIDENCE/direct.txt"
grep -q 'X-Trail: t' "$EVIDENCE/direct.txt"
grep -q 'X-Early: e' "$EVIDENCE/direct.txt"
api -G -H 'Foblet-Login: basic' -H "Foblet-Address: https://$h1" "${query[@]}" "http://$h1/extras" > "$EVIDENCE/extras.txt"
status_is extras 200
grep -qi '^X-K: v' "$EVIDENCE/extras.txt"
test "$(body extras)" = extras
if grep -qi -e '^Set-Cookie' -e '^X-Resp' -e '^Keep-Alive' -e 'X-Trail' -e 'X-Early' -e '^HTTP/[0-9.]* 1' "$EVIDENCE/extras.txt"; then exit 1; fi

step "Keep no Content-Type" "An answer the service sends without a Content-Type reaches the caller without one, not with a guessed one."
api -G -H 'Foblet-Login: basic' -H "Foblet-Address: https://$h" --data-urlencode 'body=<html>verify</html>' --data-urlencode 'notype=1' "http://$h/notype" > "$EVIDENCE/notype.txt"
status_is notype 200
test "$(body notype)" = '<html>verify</html>'
if header_line notype Content-Type | grep -q .; then exit 1; fi

step "Cut-short answer" "A service that breaks the connection before the answer is complete leaves the caller with an error, not a complete-looking answer."
if api -G -H 'Foblet-Login: basic' -H "Foblet-Address: https://$h" --data-urlencode 'cut=1' "http://$h/cut" > "$EVIDENCE/cut.txt" 2> "$EVIDENCE/cut.err"; then
  echo "the cut-short answer looked complete"
  exit 1
fi
grep -q 'verify-cut-short-start' "$EVIDENCE/cut.txt"

step "Do not follow redirects" "A 302 answer comes back as it is with its Location, and the target is not requested."
api -G -H 'Foblet-Login: basic' -H "Foblet-Address: https://$h" --data-urlencode 'status=302' --data-urlencode "location=https://$fh/verify-redirect-target" "http://$h/redirect" > "$EVIDENCE/redirect.txt"
status_is redirect 302
test "$(header_line redirect Location)" = "Location: https://$fh/verify-redirect-target"
stub requests "$fh" | jq -e 'all(.[]; .path != "/verify-redirect-target")' > /dev/null

step "Unreachable service" "A request for a host that does not resolve is answered 502 saying the host could not be reached."
api -H 'Foblet-Login: basic' -H "Foblet-Address: https://$dead" "http://$dead/x" > "$EVIDENCE/dead.txt"
status_is dead 502
grep -q "foblet: could not reach $dead" "$EVIDENCE/dead.txt"

step "Jira login" "Foblet-Login jira over api.sock logs in to a Jira behind a front login and the answer is the logged-in user."
jira-entry "$jh" verify-relay-jira verify-jira-secret-1 verify-jfront:verify-jfront-secret-1
api -H 'Foblet-Login: jira' -H "Foblet-Address: https://$jh" "http://$jh/rest/api/2/myself" > "$EVIDENCE/jira.txt"
status_is jira 200
body jira | jq -e '.name == "verify-relay-jira"' > /dev/null
stub requests "$jh" | jq -e --arg a "Basic $(printf 'verify-jfront:verify-jfront-secret-1' | base64 -w0)" 'any(.[]; .path == "/rest/api/2/myself" and .headers.Authorization == [$a])' > /dev/null
