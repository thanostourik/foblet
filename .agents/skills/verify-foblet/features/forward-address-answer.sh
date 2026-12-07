# Read an answer through a local address: no cookie, HSTS, trailers, 1xx answers or switched protocols, Location pointing at the local address, and the login blanked out wherever it comes back.
# touches: internal/address/address.go internal/forward/hide.go internal/forward/relay.go
# covers: local address request
# expects: the service's Set-Cookie is not passed back (internal/forward/relay.go: Relay) -> Drop Set-Cookie and HSTS
# expects: the service's Strict-Transport-Security is not passed back (internal/address/address.go: hideUpstream) -> Drop Set-Cookie and HSTS
# expects: a Location at the upstream is rewritten to the local address, keeping its path, query and fragment (internal/address/address.go: hideUpstream, localLocation) -> Rewrite Location
# expects: a Location with an escaped path keeps it escaped (internal/address/address.go: localLocation) -> Rewrite Location
# expects: an explicit default port in a Location is the upstream's port (internal/address/address.go: localLocation, port) -> Rewrite Location
# expects: a Location at another host, port or scheme, an unparsable one and a relative one without a leading slash are left as they are (internal/address/address.go: localLocation) -> Rewrite Location
# expects: a path-only Location stays a path (internal/address/address.go: localLocation) -> Rewrite Location under a path
# expects: an upstream under a path has that path taken off a Location, and a Location outside it is left as it is (internal/address/address.go: localLocation, basePath) -> Rewrite Location under a path
# expects: a plain http upstream has the default port 80 (internal/address/address.go: localLocation, port) -> Rewrite Location of an http upstream
# expects: the login is blanked out of the answer's headers (internal/forward/hide.go: HideSecrets) -> Hide login
# expects: the login is blanked out of the answer's body, every time it occurs, with x characters of the same length (internal/forward/hide.go: HideSecrets, blank) -> Hide login
# expects: the Basic value of the login is blanked out of what the service sends back (internal/forward/hide.go: BasicValue, HideSecrets) -> Hide login
# expects: a request that asks for a protocol upgrade is refused with 400, and nothing is sent (internal/address/address.go: New) -> Refuse upgrade
# expects: a service that switches protocols is answered 502, never handing over the connection (internal/forward/hide.go: HideSecrets) -> Refuse 101
# expects: the trailers of the service's answer are not passed back (internal/forward/relay.go: Relay) -> Drop trailers and 1xx
# expects: the 1xx answers the service sends before its answer, and their headers, are not passed back (internal/forward/relay.go: Relay) -> Drop trailers and 1xx
# expects: the answer's status and headers reach the caller as soon as they arrive, before a slow body (internal/forward/relay.go: Relay) -> Headers before a slow body
# expects: an upload with Expect: 100-continue that the service refuses before reading it is answered with the refusal, and the caller is never told to send the body (internal/forward/relay.go: Outgoing) -> Refused upload
# expects: a login split over two reads of the answer is still blanked out (internal/forward/hide.go: Read, ready) -> Hide split login
# expects: an answer's end that only looks like the start of the login is passed on at the end of the answer (internal/forward/hide.go: Read, ready) -> Keep a login-like end
# expects: a login of fewer than 8 characters is not blanked out (internal/forward/hide.go: hidden; README.md:   **A login is only blanked out of an answer when it comes back exactly as it was sent,** and only if the secret has 8 characters or more. A service that sends it back in another form, for example inside a longer encoded text, gives it away.) -> Short login
# expects: a login that comes back in another form, inside a longer encoded text, is not blanked out (README.md:   **A login is only blanked out of an answer when it comes back exactly as it was sent,** and only if the secret has 8 characters or more. A service that sends it back in another form, for example inside a longer encoded text, gives it away.) -> Another form
# expects: Git LFS gets the login blanked out of the answer, so the download that follows is refused (README.md:   **Git LFS does not work through a `git = true` address.** The git server answers an LFS request with the login, for the program to use at the server's real address. foblet blanks it out, so the download that follows is refused.) -> Git LFS
# expects: the login is blanked out of an error that quotes it (internal/forward/hide.go: HideInError, Error) -> Hide login in error
# expects: the login is blanked out of an error of reading the answer, such as a broken trailer line, which foblet logs (internal/forward/hide.go: Read, internal/forward/relay.go: Relay) -> Hide login in read error
# expects: closing the answer closes the service's answer (internal/forward/hide.go: Close) -> not driven: the local address closes the body of the answer after each answer, and no caller or log shows the difference
# expects: a hidden error still holds the error it wraps (internal/forward/hide.go: Unwrap) -> not driven: only an errors.Is or errors.As reads it, and no answer or log shows the difference

h=verify-forward-address-answer.example.com
h1=h1-verify-forward-address-answer.example.com
hb=verify-forward-address-answer-b.example.com
hc=verify-forward-address-answer-c.example.com
hd=verify-forward-address-answer-d.example.com
gh=git-verify-forward-address-answer.example.com
user=verify-answer-user
secret=verify-answer-secret-1
b64=$(printf '%s:%s' "$user" "$secret" | base64 -w0)

cleanup() {
  for name in "$h" "$h1" "$hb" "$hc" "$hd" "$gh"; do stub forget "$name" || true; done
  stub sh "rm -rf /data/git/$gh" || true
}
cleanup

# get <file> <port> <path> [curl args...]: a request as dev, with the answer's head and body saved
get() {
  local file=$1 port=$2 path=$3
  shift 3
  box dev curl -s -i -G --max-time 10 "$@" "http://127.0.0.1:$port$path" > "$EVIDENCE/$file.txt"
}
status_is() { head -n 1 "$EVIDENCE/$1.txt" | grep -q " $2 "; }
header_line() { tr -d '\r' < "$EVIDENCE/$1.txt" | sed '/^$/q' | grep -i "^$2:" || true; }
body() { tr -d '\r' < "$EVIDENCE/$1.txt" | sed '1,/^$/d'; }
x() { printf 'x%.0s' $(seq 1 "$1"); }
# loc <port> <location> <expected>: the answer to a service redirecting to <location> says <expected>
n=0
loc() {
  n=$((n + 1))
  get "loc$n" "$1" /redirect --data-urlencode "location=$2" --data-urlencode status=302
  status_is "loc$n" 302
  test "$(header_line "loc$n" Location)" = "Location: $3"
}

step "Start box" "A box with five local addresses: an https echo service, an HTTP/1.1 one, one under a path, a plain http one and one with a short login."
box up > /dev/null
address-add answer "https://$h" 7412 "$user" "$secret"
address-add answerone "https://$h1" 7413 "$user" "$secret"
address-add answerbase "https://$hb/base" 7414 "$user" "$secret"
address-add answerhttp "http://$hc" 7415 "$user" "$secret"
address-add answershort "https://$hd" 7416 "$user" short-7
for port in 7412 7413 7414 7415 7416; do wait_for 20 box dev curl -sf -o /dev/null "http://127.0.0.1:$port/ready"; done

step "Drop Set-Cookie and HSTS" "The service's Set-Cookie and Strict-Transport-Security headers do not reach the caller, other headers do."
get cookie 7412 /cookie --data-urlencode 'header=Set-Cookie:s=1' --data-urlencode 'header=Strict-Transport-Security:max-age=1' --data-urlencode 'header=X-K:v'
status_is cookie 200
grep -qi '^X-K: v' "$EVIDENCE/cookie.txt"
if grep -qi -e '^Set-Cookie' -e '^Strict-Transport-Security' "$EVIDENCE/cookie.txt"; then exit 1; fi

step "Rewrite Location" "A Location at the upstream points at the local address afterwards; others are left alone."
local=http://127.0.0.1:7412
loc 7412 "https://$h/next/page?a=1&b=2#frag" "$local/next/page?a=1&b=2#frag"
loc 7412 "https://$h/a%2Fb/c" "$local/a%2Fb/c"
loc 7412 "https://$h:443/x" "$local/x"
loc 7412 "https://${h^^}/up" "$local/up"
loc 7412 "https://other.example.com/x" "https://other.example.com/x"
loc 7412 "https://$h:8443/x" "https://$h:8443/x"
loc 7412 "http://$h/x" "http://$h/x"
loc 7412 "next/page" "next/page"
loc 7412 "//other.example.com/x" "//other.example.com/x"
loc 7412 "http://%zz" "http://%zz"

step "Rewrite Location under a path" "With an upstream under /base, the path is taken off a Location at it, a path-only Location stays a path, and one outside /base is left alone."
base=http://127.0.0.1:7414
loc 7412 "/rel/x?a=1" "/rel/x?a=1"
loc 7414 "/base/x?q=1" "/x?q=1"
loc 7414 "/base" "/"
loc 7414 "https://$hb/base/y" "$base/y"
loc 7414 "https://$hb/base" "$base/"
loc 7414 "/basement" "/basement"
loc 7414 "/other/x" "/other/x"
loc 7414 "https://$hb/outside" "https://$hb/outside"

step "Rewrite Location of an http upstream" "With a plain http upstream, a Location at port 80 is rewritten and one at port 8080 is not."
loc 7415 "http://$hc/x" "http://127.0.0.1:7415/x"
loc 7415 "http://$hc:80/y" "http://127.0.0.1:7415/y"
loc 7415 "http://$hc:8080/x" "http://$hc:8080/x"
loc 7415 "https://$hc/x" "https://$hc/x"

step "Hide login" "The login, as its secret and as its Basic value, comes back from the service as x characters of the same length in headers and body, every time."
get echo 7412 /echo
status_is echo 200
body echo | jq -e --arg a "Basic $(x ${#b64})" '.headers.Authorization == [$a]' > /dev/null
stub requests "$h" | jq -e --arg a "Basic $b64" '.[-1] | .path == "/echo" and .headers.Authorization == [$a]' > /dev/null
get hide 7412 /hide --data-urlencode "body=pre $secret post $secret" --data-urlencode "header=X-Echo:$secret" --data-urlencode "header=X-Basic:$b64"
status_is hide 200
test "$(body hide)" = "pre $(x ${#secret}) post $(x ${#secret})"
test "$(header_line hide X-Echo)" = "X-Echo: $(x ${#secret})"
test "$(header_line hide X-Basic)" = "X-Basic: $(x ${#b64})"
grep -q "^Content-Length: $((10 + 2 * ${#secret}))" "$EVIDENCE/hide.txt"
if grep -q -e "$secret" -e "$b64" "$EVIDENCE/hide.txt"; then exit 1; fi

step "Refuse upgrade" "A request asking to switch to websocket is refused with 400 before it is sent, so what the service would send on the switched connection never arrives."
before=$(stub requests "$h1" | jq length)
box dev bash -c 'exec 3<> /dev/tcp/127.0.0.1/7413
printf "GET /upgrade?upgrade=leak-%s HTTP/1.1\r\nHost: 127.0.0.1:7413\r\nConnection: Upgrade, close\r\nUpgrade: websocket\r\n\r\n" "$1" >&3
timeout 10 cat <&3' _ "$secret" > "$EVIDENCE/upgrade.txt"
head -n 1 "$EVIDENCE/upgrade.txt" | grep -q ' 400 '
grep -q 'foblet: a protocol upgrade is not forwarded' "$EVIDENCE/upgrade.txt"
if grep -q "$secret" "$EVIDENCE/upgrade.txt"; then exit 1; fi
test "$(stub requests "$h1" | jq length)" = "$before"

step "Refuse 101" "A service that answers 101 to a request that asked for no upgrade is answered 502, never handing over the connection."
get switch 7413 /switch --data-urlencode "upgrade=leak-$secret"
status_is switch 502
grep -q 'foblet: the service switched protocols, which is not forwarded' "$EVIDENCE/switch.txt"
if grep -q "$secret" "$EVIDENCE/switch.txt"; then exit 1; fi

step "Drop trailers and 1xx" "A 103 answer and a trailer that carry the login, sent around the service's answer, do not reach the caller; the answer itself does."
extras=(--data-urlencode "early=X-Early:$secret" --data-urlencode "trailer=X-Trail:$secret" --data-urlencode 'body=extras')
box dev curl -s -i -G --max-time 10 "${extras[@]}" "https://$h1/extras" > "$EVIDENCE/extras-direct.txt"
head -n 1 "$EVIDENCE/extras-direct.txt" | grep -q ' 103 '
grep -q "X-Early: $secret" "$EVIDENCE/extras-direct.txt"
grep -q "X-Trail: $secret" "$EVIDENCE/extras-direct.txt"
get extras 7413 /extras "${extras[@]}"
status_is extras 200
test "$(body extras)" = extras
if grep -q -e '^HTTP/[0-9.]* 1' -e 'X-Early' -e 'X-Trail' -e "$secret" "$EVIDENCE/extras.txt"; then exit 1; fi

step "Headers before a slow body" "An answer whose body the service sends 4 s after its headers shows its status to the caller at once, then the whole body."
get slow 7413 /slow --data-urlencode 'body=slow-body' --data-urlencode 'wait=4000' -w '\n%{time_starttransfer} %{time_total}'
read -r first total <<< "$(tail -n 1 "$EVIDENCE/slow.txt")"
status_is slow 200
grep -q '^slow-body' "$EVIDENCE/slow.txt"
awk -v first="$first" -v total="$total" 'BEGIN { exit !(total - first >= 3) }'

step "Refused upload" "A 1 MiB upload with Expect: 100-continue that the service answers 401 without reading it gets the 401, and no 100 Continue."
box dev sh -c 'head -c 1048576 /dev/zero > /tmp/verify-answer-upload.bin'
box dev curl -s -i --max-time 15 --expect100-timeout 10 -H 'Expect: 100-continue' --data-binary @/tmp/verify-answer-upload.bin "http://127.0.0.1:7413/upload?unread=401" > "$EVIDENCE/refused-upload.txt"
head -n 1 "$EVIDENCE/refused-upload.txt" | grep -q ' 401 '
if grep -q '100 Continue' "$EVIDENCE/refused-upload.txt"; then exit 1; fi
stub requests "$h1" | jq -e 'any(.[]; .path == "/upload?unread=401")' > /dev/null

step "Hide split login" "A service that sends the login in two writes, split inside it, still has it blanked out."
get split 7412 /split --data-urlencode "body=AAAA$secret""BBBB" --data-urlencode 'split=9'
status_is split 200
test "$(body split)" = "AAAA$(x ${#secret})BBBB"

step "Keep a login-like end" "An answer that ends with the first characters of the login arrives whole."
get tail 7412 /tail --data-urlencode "body=tail-${secret:0:10}"
status_is tail 200
test "$(body tail)" = "tail-${secret:0:10}"

step "Short login" "A login of 7 characters that the service sends back is not blanked out."
get short 7416 /short --data-urlencode 'body=short-7'
status_is short 200
test "$(body short)" = short-7

step "Another form" "A login that comes back inside a longer base64 text is not blanked out."
encoded=$(printf 'pre:%s:post' "$secret" | base64 -w0)
get form 7412 /form --data-urlencode "body=$encoded"
status_is form 200
test "$(body form)" = "$encoded"

step "Git LFS" "The LFS answer of a git = true address holds the login blanked out, and the download with it is refused where the real login is accepted."
stub git-host "$gh" basic "$user:$secret"
stub git-repo "$gh" lfs
box dev curl -s -X POST -H 'Content-Type: application/vnd.git-lfs+json' --data '{"operation":"download","objects":[]}' --max-time 10 "http://127.0.0.1:7412/lfs.git/info/lfs/objects/batch" > "$EVIDENCE/lfs.json"
auth=$(jq -r '.headers.Authorization[0]' "$EVIDENCE/lfs.json")
test "$auth" = "Basic $(x ${#b64})"
refs="https://$gh/lfs.git/info/refs?service=git-upload-pack"
test "$(box dev curl -s -o /dev/null -w '%{http_code}' --max-time 10 -H "Authorization: $auth" "$refs")" = 401
test "$(box dev curl -s -o /dev/null -w '%{http_code}' --max-time 10 -u "$user:$secret" "$refs")" = 200

step "Hide login in error" "A service that answers no HTTP and quotes the login gets a 502 with the login blanked out."
get garbage 7413 /garbage --data-urlencode "garbage=pre-$secret-post"
status_is garbage 502
grep -q "could not reach $h1" "$EVIDENCE/garbage.txt"
grep -q "pre-$(x ${#secret})-post" "$EVIDENCE/garbage.txt"
if grep -q "$secret" "$EVIDENCE/garbage.txt"; then exit 1; fi

step "Hide login in read error" "A broken trailer line that quotes the login ends the answer, and foblet's log shows it blanked out."
if get trailer 7413 /trailer --data-urlencode "trailerjunk=$secret"; then
  grep -q 'verify-trailer-never' "$EVIDENCE/trailer.txt" && exit 1
fi
wait_for 15 sh -c "box root journalctl -u foblet -o cat --no-pager | grep -q 'Bad Line $(x ${#secret})'"
box root journalctl -u foblet -o cat --no-pager > "$EVIDENCE/journal.txt"
if grep -q "$secret" "$EVIDENCE/journal.txt"; then exit 1; fi
